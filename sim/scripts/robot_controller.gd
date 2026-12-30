extends CharacterBody3D
## Unified RMUC 2027 Robot Controller supporting:
## - tunnel_sentry (low-profile < 260mm, 6 stances, RL/Player)
## - tunnel_infantry (low-profile < 260mm, crossing buffs)
## - leg_infantry (manual wheel-leg drive, step pull-up and AI navigation vaults)

const PROJECTILE_SCRIPT = preload("res://scripts/projectile.gd")
const Ballistics = preload("res://scripts/pellet_physics.gd")
const MESH_BUILDER = preload("res://scripts/robot_mesh_builder.gd")
const LegMotion = preload("res://scripts/leg_motion.gd")
const LEG_MOTOR = preload("res://assets/audio/leg_drive.wav")
const LEG_CONTACT = preload("res://assets/audio/leg_contact.wav")
const LEG_STOP = preload("res://assets/audio/leg_stop.wav")
const CALLSIGN_LAYER := 4 # Independent of layer 2 tracers and hit effects.
# Extra manual depression allows the driver to inspect the front deck.
const MANUAL_MIN_PITCH := deg_to_rad(-44.0)

# Player wheel-leg drive. Times are in seconds, accelerations in m/s².
const LEG_DRIVE_ACCEL := 10.0
const LEG_BRAKE_ACCEL := 14.0
const LEG_IMPACT_SPEED_LOSS := 0.30
const LEG_SWITCH_ANGLE := deg_to_rad(140.0)
# Minimum alignment of the nose, sight and (when braced) approach to the wall.
# Allow for float precision in chassis transforms and contact normals at the limit.
const LEG_JUMP_ALIGNMENT := cos(deg_to_rad(20.0)) - 0.00001
const LEG_STEP_ALIGNMENT := cos(deg_to_rad(30.0)) - 0.00001
const LEG_STEP_MIN_RISE := 0.075
const LEG_CURB_PROBE_HEIGHT := 0.018 # Above the tire origin, below a 5 cm rim even with the collision margin.
const LEG_BEAM_APPROACH := 1.15 # Axle to beam centre, including the powered stroke.
const LEG_YAW_SPEED := 11.0
const LEG_YAW_ACCEL := 110.0

@export var robot_id: String = "red_infantry_1"
@export var team: String = "red"
@export var archetype: String = "tunnel_infantry"
@export var control_mode: String = "player" # "player", "rl_ai", "remote"
@export var peer_owner_id: int = 1

# Combat & RMUC 2027 state
var max_hp: float = 150.0
var hp: float = 150.0
var heat: float = 0.0
var heat_limit: float = 200.0
var cooling_rate: float = 5.0
var base_speed_lv1: float = 2.70
var level: int = 1
var xp: float = 0.0
var ammo: int = 200
var is_alive: bool = true
var weakened: bool = false # Official RMUC 2027 Sec 5.3.2: free in-place respawn starts Weakened (10% HP, gun locked, cure at Supply/Base/Outpost)
var weakened_invuln_elapsed: float = 0.0
var respawn_timer: float = 0.0
var dead_elapsed: float = 0.0
var invuln_timer: float = 0.0 # Only granted after respawn, not at match start!
var buyback_boost_timer: float = 0.0
var buyback_gun_lock_timer: float = 0.0 # Official RMUC 2027 Table 5-7: 3s invuln after buyback cannot fire!
var remote_heal_cd: float = 0.0 # Pending delivery, shared with the existing LAN and AI fields.
var _heal_remainder := 0.0
var remote_heal_uses: int = 0
var ammo_delivery_s := 0.0
var damage_received := 0.0
var other_damage_received := 0.0
var supply_ammo_accum: float = 0.0
var sentry_free_ammo_bank: float = 0.0
var sentry_free_ammo_grants: int = 0
var _ai_wall_block_time: float = 0.0
var _ai_prev_pos: Vector3 = Vector3.ZERO
var _ai_vault_dir: Vector3 = Vector3.ZERO
var _ai_vault_timer: float = 0.0
var _ai_strafe_dir: float = 1.0
var _ai_strafe_timer: float = 0.0
var _ai_unstuck_timer: float = 0.0
var _ai_unstuck_dir: Vector3 = Vector3.ZERO
var buyback_count: int = 0
var time_since_combat: float = 99.0
var recent_dmg_taken_2s: float = 0.0

# Sentry 6 stances + independent 15s enhanced budgets + 180s normal-stance cumulative decay
var stance: String = "mobile"
var stance_cd: float = 0.0
var enh_budgets: Dictionary = {"enh_mobile": 15.0, "enh_attack": 15.0, "enh_defense": 15.0}
var normal_stance_used: Dictionary = {"mobile": 0.0, "attack": 0.0, "defense": 0.0}
var _heat_tick_accum: float = 0.0
var overheat_active: bool = false
var permanent_gun_lock := false
var radar_progress := 0.0
var radar_change := 0.0
var radar_silence := 0.0

# Crossing buffs (RMUC 2027 Sec 5.6.4.5 Combo 50% defense)
const TerrainCards = preload("res://scripts/terrain_cards.gd")
var cards := TerrainCards.new()
var tunnel_cooling_timer: float = 0.0
var crossing_def_timer: float = 0.0
var active_crossing_types: Dictionary = {}

# Movement & Gimbal (with 2nd-order gimbal motor velocity states matching MPC plant!)
var gimbal_yaw: float = 0.0
var gimbal_pitch: float = 0.0
var gimbal_yaw_rate: float = 0.0
var gimbal_pitch_rate: float = 0.0
var spin_top_enabled: bool = false
var player_input_blocked := false
var _spin_held := false
var _wait_mouse_release := false
var leg_spin_down_timer: float = 0.0
var leg_reversed := false
var leg_returning := false
var _leg_yaw_rate := 0.0
var _space_held := false
var _leg_was_spinning: bool = false
var _wheel_was_spinning: bool = false
var _wheel_spin_exit_timer: float = 0.0
var jump_cd: float = 0.0
var leg_lift := 0.0 # Fraction of the mechanical travel, zero at the lower stop.
var _jump_start_y := NAN # Navigation jumps use the original AI trajectory.
var _legs := LegMotion.new()
var _previous_leg_lift := 0.0
var _lip_drive := Vector3.ZERO
var _body_vertical_speed := 0.0
var _previous_sight_offset := 0.0
var _gravity: float = ProjectSettings.get_setting("physics/3d/default_gravity", 9.81)
var stand_high := false
var stand_lift := 0.0 # Portion of the lift measured from the physical wheel contact plane.
var _step_height := 0.0
var _step_remaining := 0.0
var _step_forward := Vector3.ZERO
var _step_distance := 0.0
var fire_cd: float = 0.0
var _fire_hint_cd: float = 0.0
var first_person: bool = true
var auto_aim_active: bool = false
var rune_mode := false
var _rune_shot_pending := false

# External Auto-Aim command (from AimBridge)
var ext_aim_valid: bool = false
var ext_aim_yaw: float = 0.0
var ext_aim_pitch: float = 0.0
var ext_aim_fire: bool = false

# RL AI target state (from RLBridge)
var rl_target_node_idx: int = -1
var rl_target_node_name: String = ""
var rl_has_spatial_target: bool = false
var rl_spatial_target_pos: Vector3 = Vector3.ZERO
var _last_spatial_target_pos: Vector3 = Vector3(999.0, 999.0, 999.0)
var rl_fire_intent: String = "combat"
var rl_hit_rate: float = 0.42
var rl_ai_fire_accum: float = 0.0
var ai_stuck_timer: float = 0.0
var ai_last_pos: Vector3 = Vector3.ZERO
var _last_nav_target_idx: int = -2
var _ai_scan_accum: float = 0.0
var _ai_visible_enemies: Array = []
var _ai_closest_enemy_dist: float = 1e9
var _ai_has_outpost_los: bool = false
var _ai_outpost_site: String = ""
var _ai_outpost_pt: Vector3 = Vector3.ZERO
var _ai_has_base_los: bool = false
var _ai_active_target_kind: String = "none" # "robot", "outpost", "base", "none"
var _ai_locked_enemy_id: String = ""
var _ai_lock_hold_timer: float = 0.0
var _ai_target_kind_hold_timer: float = 0.0
var _ai_close_defense_latch: bool = false
var _ai_last_aim_slot_sig: String = ""
var _ai_smooth_cmd_yaw: float = 0.0
var _ai_smooth_cmd_pitch: float = 0.0
var _ai_smooth_cmd_inited: bool = false
var _last_hp_label_text: String = ""

# Realistic Tunnel Gimbal Roll-Fold state machine ("normal" -> "folding" -> "crawling" -> "unfolding")
var tunnel_fold_state: String = "normal"
var tunnel_fold_alpha: float = 0.0
var _landing_jump_lock: float = 0.0
var _was_on_floor_prev: bool = true
var _jump_buffer_timer: float = 0.0
var _prev_horiz_vel: Vector3 = Vector3.ZERO
var _susp_pitch: float = 0.0
var _susp_roll: float = 0.0
var _susp_y: float = 0.0
var _susp_y_vel: float = 0.0
var _prev_vy: float = 0.0
var _hit_flinch_pitch: float = 0.0
var _hit_flinch_roll: float = 0.0
var _muzzle_flash_timer: float = 0.0
var _recoil_offset: float = 0.0
var _player_builtin_aim_locked: bool = false
var _player_rune_aim_active: bool = false
var _player_locked_target_id: String = ""
var _player_aim_fire_window_ok: bool = true

# Native C++20 250 Hz Isomorphic Auto-Aim (real IPPE + V-APF + Idea-5 + RK2 + MPC for EVERY AI robot!)
static var _next_ai_slot_id: int = 1
var ai_aim_slot_id: int = 0
var native_accel: Object = null
var ai_aim_locked: bool = false
var ai_aim_p_hit: float = 0.0
var armor_plates: Array = []
var accent_nodes: Array = []
var _power_visual_alive: bool = true
var _dead_droop_alpha: float = 0.0

# Network interpolation state (for "remote" mode)
var net_target_pos: Vector3 = Vector3.ZERO
var net_target_leg_lift := 0.0
var net_target_stand_lift := 0.0
var net_target_chassis_yaw: float = 0.0
var net_target_gimbal_yaw: float = 0.0
var net_target_gimbal_pitch: float = 0.0

# Scene child references
static var _label_3d_font: SystemFont = null
const STANCE_CN := {
	"mobile": "机动",
	"attack": "进攻",
	"defense": "防御",
	"enh_mobile": "强机动",
	"enh_attack": "强进攻",
	"enh_defense": "强防御",
}
var chassis_visual: Node3D
var cad_rig: MESH_BUILDER.CadRig
var gimbal_yaw_node: Node3D
var gimbal_pitch_node: Node3D
var barrel_visual: Node3D
var muzzle_node: Node3D
var muzzle_flash: MeshInstance3D
var aim_cam_anchor: Node3D
var cam_fpv: Camera3D
var cam_tpv: Camera3D
var _previous_player_position := Vector3.ZERO
var _previous_fold := 0.0
var _chassis_visual_previous_position := Vector3.ZERO
var _chassis_visual_previous_rotation := Vector3.ZERO
var _chassis_visual_physics_position := Vector3.ZERO
var _chassis_visual_physics_rotation := Vector3.ZERO
var aim_viewport: SubViewport
var aim_camera: Camera3D
var nav_agent: NavigationAgent3D
var hp_label_3d: Label3D
var spec: Dictionary = {}
var chassis_half_size: Vector2
var _wall_normals: Array[Vector2] = []
var _wall_probe := KinematicCollision3D.new()
var penalty := preload("res://scripts/assembly_penalty.gd").new()

func _ready() -> void:
	set_process(false)
	name = robot_id
	ai_aim_slot_id = _next_ai_slot_id
	_next_ai_slot_id += 1
	spec = GameConfig.ARCHETYPES.get(archetype, GameConfig.ARCHETYPES["tunnel_infantry"])
	base_speed_lv1 = float(spec["base_speed"])
	if archetype == "tunnel_sentry":
		level = 10
		xp = 0.0
		max_hp = float(spec["max_hp"])
		heat_limit = float(spec["heat_limit"])
		cooling_rate = float(spec["cooling_rate"])
	else:
		level = 1
		xp = 0.0
		apply_infantry_level_stats(false)
	hp = max_hp
	ammo = int(spec["initial_ammo"])
	chassis_half_size = configure_chassis(self, spec)
	_build_visual_and_cameras()
	if is_instance_valid(chassis_visual):
		chassis_visual.rotation.y = gimbal_yaw
		_sync_gimbal_rotation()
		cad_rig.update_drive(chassis_visual, Vector3.ZERO, 0.0)
		cad_rig.update_gimbal(chassis_visual, gimbal_yaw_node, gimbal_pitch_node, tunnel_fold_alpha, 0.0)
		_chassis_visual_previous_position = chassis_visual.position
		_chassis_visual_physics_position = chassis_visual.position
		_chassis_visual_previous_rotation = chassis_visual.rotation
		_chassis_visual_physics_rotation = chassis_visual.rotation
		net_target_chassis_yaw = chassis_visual.rotation.y
	net_target_pos = global_position
	ai_last_pos = global_position
	_ai_prev_pos = global_position

static func configure_chassis(body: CharacterBody3D, dimensions: Dictionary) -> Vector2:
	body.floor_max_angle = deg_to_rad(34.0)
	body.floor_snap_length = 0.12
	body.wall_min_slide_angle = 0.0
	body.safe_margin = 0.012
	body.collision_layer = 2
	# Both assembly ramps are drivable. Only tunnel cars use cliff guardrails.
	body.collision_mask = 1 | 2
	if not dimensions["can_jump"]:
		body.collision_mask |= 16

	# A native box keeps the old hull's outer dimensions and tunnel clearance
	# while avoiding repeated convex-hull contacts on triangulated terrain.
	var box := BoxShape3D.new()
	box.size = Vector3(dimensions["chassis_width"] * 0.96, dimensions["chassis_height"],
		dimensions["chassis_length"] * 0.96)
	var cs := CollisionShape3D.new()
	cs.name = "ChassisCollider"
	cs.shape = box
	cs.position.y = box.size.y * 0.5
	body.add_child(cs)
	return Vector2(box.size.x, box.size.z) * 0.5

func _build_visual_and_cameras() -> void:
	var h := float(spec["chassis_height"])
	var built: Dictionary = MESH_BUILDER.build_robot_visuals(self, team, spec)
	chassis_visual = built["chassis_visual"]
	cad_rig = built["rig"]
	armor_plates = built["armor_plates"]
	accent_nodes = built.get("accent_nodes", [])
	gimbal_yaw_node = built["gimbal_yaw_node"]
	gimbal_pitch_node = built["gimbal_pitch_node"]
	barrel_visual = cad_rig.barrel
	muzzle_node = built["muzzle_node"]
	muzzle_flash = built.get("muzzle_flash", null)
	# Coaxial optical camera anchor at EXACT gimbal rotation center (0mm lever arm, +45mm exact vertical extrinsic)
	aim_cam_anchor = Node3D.new()
	aim_cam_anchor.name = "AimCamAnchor"
	aim_cam_anchor.position = Vector3(0.0, 0.045, 0.0)
	gimbal_pitch_node.add_child(aim_cam_anchor)

	# Ride the physical pitch carriage, including Guigui's RollFold parent.
	# The dedicated server has only the logical sight, no imported meshes.
	cam_fpv = Camera3D.new()
	cam_fpv.name = "OperatorCamera"
	cam_fpv.position = MESH_BUILDER.CadRig.LEG_VIDEO if cad_rig.leg else MESH_BUILDER.CadRig.GUI_VIDEO
	cam_fpv.fov = 78.0 if cad_rig.leg else 80.0
	cam_fpv.cull_mask &= ~CALLSIGN_LAYER
	cam_fpv.near = 0.012
	cam_fpv.current = false
	var carrier := cad_rig.pitch if cad_rig.pitch else gimbal_pitch_node
	carrier.add_child(cam_fpv)

	# Third-Person Chase Camera (mounted under gimbal_pitch_node so vertical mouse look works in TPV too!)
	cam_tpv = Camera3D.new()
	cam_tpv.position = Vector3(0.0, 0.68, 1.68)
	cam_tpv.rotation.x = deg_to_rad(-13.0)
	cam_tpv.fov = 72.0
	cam_tpv.current = false
	gimbal_pitch_node.add_child(cam_tpv)

	# Chase and observer cameras show full callsigns. FPV uses the HUD roster.
	if _label_3d_font == null:
		_label_3d_font = SystemFont.new()
		_label_3d_font.font_names = PackedStringArray(["Microsoft YaHei UI", "Microsoft YaHei", "PingFang SC", "Noto Sans CJK SC"])
		_label_3d_font.font_weight = 700
	hp_label_3d = Label3D.new()
	hp_label_3d.layers = CALLSIGN_LAYER
	hp_label_3d.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	hp_label_3d.position = Vector3(0.0, h + 0.36, 0.0)
	hp_label_3d.billboard = BaseMaterial3D.BILLBOARD_ENABLED
	hp_label_3d.font = _label_3d_font
	hp_label_3d.font_size = 22
	hp_label_3d.pixel_size = 0.0034
	hp_label_3d.outline_size = 9
	hp_label_3d.outline_modulate = Color(0.03, 0.05, 0.08, 0.94)
	hp_label_3d.modulate = Color(1.0, 0.44, 0.48) if team == "red" else Color(0.42, 0.76, 1.0)
	add_child(hp_label_3d)

	# NavigationAgent3D (Layer 1 = wheeled/tunnel paths; Layer 2 = wheel-leg step/vantage jump-links!)
	nav_agent = NavigationAgent3D.new()
	nav_agent.path_desired_distance = 0.35
	nav_agent.target_desired_distance = 0.40
	nav_agent.radius = 0.26
	nav_agent.navigation_layers = 3 if bool(spec["can_jump"]) else 1
	add_child(nav_agent)

func ensure_aim_viewport() -> void:
	if is_instance_valid(aim_viewport):
		return
	# Lazily create SubViewport ONLY for the player's controlled robot (saves 5 unused GPU FBOs!)
	aim_viewport = SubViewport.new()
	aim_viewport.name = "AimViewport"
	aim_viewport.size = Vector2i(640, 480)
	aim_viewport.msaa_3d = Viewport.MSAA_DISABLED
	aim_viewport.positional_shadow_atlas_size = 0
	aim_viewport.render_target_update_mode = SubViewport.UPDATE_DISABLED
	add_child(aim_viewport)

	aim_camera = Camera3D.new()
	aim_camera.fov = 45.0 # Matches Daedalus 4:3 optical camera FOV
	aim_camera.near = 0.45 # Clips own barrel/turret (<0.41m) cleanly with ZERO lever-arm extrinsic offset!
	aim_camera.cull_mask = 1 # World geometry only.
	aim_viewport.add_child(aim_camera)

func set_active_camera(enabled: bool) -> void:
	if not is_instance_valid(cam_fpv) or not is_instance_valid(cam_tpv):
		return
	set_process(enabled and first_person)
	_previous_player_position = global_position
	_previous_fold = tunnel_fold_alpha
	if not enabled:
		cam_fpv.current = false
		cam_tpv.current = false
		return
	cam_fpv.current = first_person
	cam_tpv.current = not first_person

func toggle_camera_view() -> void:
	first_person = not first_person
	set_active_camera(true)

func enable_aim_camera(enabled: bool) -> void:
	if is_instance_valid(aim_viewport):
		aim_viewport.render_target_update_mode = SubViewport.UPDATE_ALWAYS if enabled else SubViewport.UPDATE_DISABLED

func get_aim_camera_image() -> Image:
	if not is_instance_valid(aim_viewport):
		return null
	return aim_viewport.get_texture().get_image()

func _process(_delta: float) -> void:
	_render_player_pose(clampf(Engine.get_physics_interpolation_fraction(), 0.0, 1.0))

func _render_player_pose(alpha: float) -> void:
	# Apply one shared interpolation to the body, barrel and video camera.
	# The movement residual must be discarded on teleport and respawn.
	var offset := _previous_player_position - global_position
	if not is_alive or control_mode != "player" or offset.length_squared() >= 0.01:
		offset = Vector3.ZERO
	chassis_visual.position = _chassis_visual_previous_position.lerp(_chassis_visual_physics_position, alpha) \
		+ global_basis.inverse() * offset * (1.0 - alpha)
	chassis_visual.rotation = Vector3(
		lerp_angle(_chassis_visual_previous_rotation.x, _chassis_visual_physics_rotation.x, alpha),
		lerp_angle(_chassis_visual_previous_rotation.y, _chassis_visual_physics_rotation.y, alpha),
		lerp_angle(_chassis_visual_previous_rotation.z, _chassis_visual_physics_rotation.z, alpha))
	var fold := lerpf(_previous_fold, tunnel_fold_alpha, alpha)
	var elevation := _sight_pitch(fold, alpha) if is_alive else gimbal_pitch_node.rotation.x
	if cad_rig.leg and control_mode == "player" and _previous_leg_lift != leg_lift:
		cad_rig.pose_legs(lerpf(_previous_leg_lift, leg_lift, alpha))
	cad_rig.pose_head(chassis_visual, gimbal_yaw_node, elevation, fold)
	if not cad_rig.pitch:
		cam_fpv.rotation.z = MESH_BUILDER.CadRig.fold_roll(fold)

func _sight_pitch(fold: float, alpha := 1.0) -> float:
	var disturbance := lerpf(_previous_sight_offset, _legs.sight_offset, alpha) if control_mode == "player" else 0.0
	return clampf(gimbal_pitch * (1.0 - fold) + disturbance, MANUAL_MIN_PITCH, deg_to_rad(44.0))

func transmitted_pitch() -> float:
	return _sight_pitch(0.0) if cad_rig.leg and control_mode == "player" else gimbal_pitch

func body_velocity() -> Vector3:
	if cad_rig.leg and control_mode == "player":
		return Vector3(velocity.x, _body_vertical_speed, velocity.z)
	return velocity

func _sync_gimbal_rotation() -> void:
	gimbal_yaw_node.rotation.y = gimbal_yaw
	gimbal_pitch_node.rotation.x = _sight_pitch(tunnel_fold_alpha)

func _spin_chassis(angle: float) -> void:
	# Rebuild the YXZ rotation from a bounded heading. Accumulating basis
	# products in a long spin introduces scale into the gimbal transform.
	chassis_visual.rotation.y = wrapf(chassis_visual.rotation.y + angle, -PI, PI)

func _physics_process(delta: float) -> void:
	_previous_fold = tunnel_fold_alpha
	_previous_leg_lift = leg_lift
	_previous_sight_offset = _legs.sight_offset
	if is_instance_valid(chassis_visual):
		_chassis_visual_previous_position = _chassis_visual_physics_position
		_chassis_visual_previous_rotation = _chassis_visual_physics_rotation
		# _process() temporarily places the mesh at an interpolated render pose.
		# Restore the authoritative pose before physics-side visual calculations.
		chassis_visual.position = _chassis_visual_physics_position
		chassis_visual.rotation = _chassis_visual_physics_rotation
	_update_timers_and_heat(delta)
	_update_hp_label()

	if is_instance_valid(aim_camera) and is_instance_valid(aim_cam_anchor) and is_instance_valid(aim_viewport):
		if aim_viewport.render_target_update_mode != SubViewport.UPDATE_ONCE:
			aim_camera.global_transform = aim_cam_anchor.global_transform

	visible = true
	if _power_visual_alive != is_alive:
		_power_visual_alive = is_alive
		MESH_BUILDER.set_robot_powered(armor_plates, accent_nodes, team, is_alive)
		if not is_alive and is_instance_valid(muzzle_flash):
			muzzle_flash.visible = false
			_muzzle_flash_timer = 0.0

	if not is_alive:
		_step_powered_off(delta)
		_record_chassis_visual_pose(delta)
		return

	if _dead_droop_alpha > 0.0:
		_dead_droop_alpha = maxf(0.0, _dead_droop_alpha - delta * 4.0)
		if not cad_rig.leg:
			chassis_visual.position.y = -0.008 * _dead_droop_alpha

	var on_floor_now := is_on_floor()
	if on_floor_now and not _was_on_floor_prev:
		_landing_jump_lock = 0.14
		if not cad_rig.leg:
			_susp_y_vel -= clampf(-_prev_vy, 0.5, 7.5) * 0.045
	_was_on_floor_prev = on_floor_now
	_prev_vy = velocity.y
	if _landing_jump_lock > 0.0:
		_landing_jump_lock = maxf(0.0, _landing_jump_lock - delta)
	if _jump_buffer_timer > 0.0:
		_jump_buffer_timer = maxf(0.0, _jump_buffer_timer - delta)

	_update_tunnel_fold(delta)

	match control_mode:
		"player":
			_previous_player_position = global_position
			_step_player(delta)
		"rl_ai":
			if _legs.phase != LegMotion.Phase.IDLE or _legs.loading_step:
				_reset_leg_motion()
			if stand_high or stand_lift > 0.0 or climbing_step():
				_reset_stand()
			_step_rl_ai(delta)
		"remote":
			_step_remote(delta)

	_sync_gimbal_rotation()
	_update_visual_physics_fx(delta)
	_record_chassis_visual_pose(delta)

func _record_chassis_visual_pose(delta: float) -> void:
	if not is_instance_valid(chassis_visual):
		return
	cad_rig.update_drive(chassis_visual, velocity, delta, leg_lift, stand_lift)
	if cad_rig.leg:
		_sync_leg_collider()
	_chassis_visual_physics_position = chassis_visual.position
	_chassis_visual_physics_rotation = chassis_visual.rotation
	cad_rig.update_gimbal(chassis_visual, gimbal_yaw_node, gimbal_pitch_node, tunnel_fold_alpha, delta)

func _sync_leg_collider() -> void:
	var collider: CollisionShape3D = $ChassisCollider
	var box: BoxShape3D = collider.shape
	var height := float(spec.chassis_height) + stand_lift * LegMotion.TRAVEL
	if not is_equal_approx(box.size.y, height):
		box.size.y = height
		collider.position.y = height * 0.5
		if is_instance_valid(hp_label_3d):
			hp_label_3d.position.y = height + 0.36

func _update_visual_physics_fx(delta: float) -> void:
	## Body suspension, muzzle flash and recoil. The CAD rig owns all joint motion.
	if DisplayServer.get_name() == "headless":
		return
	var horiz_vel := Vector3(velocity.x, 0.0, velocity.z)
	var dt := maxf(delta, 0.001)
	var horiz_acc := (horiz_vel - _prev_horiz_vel) / dt
	_prev_horiz_vel = horiz_vel

	if is_instance_valid(chassis_visual):
		# The operator's wheel-leg heading is controlled in the physics loop.
		if not spin_top_enabled and control_mode != "remote" and penalty.chassis_s <= 0.0:
			if archetype == "leg_infantry":
				if control_mode == "rl_ai" and horiz_vel.length_squared() > 0.03:
					var travel_yaw := atan2(-horiz_vel.x, -horiz_vel.z)
					var cur_y := chassis_visual.rotation.y
					var tgt_y := travel_yaw if absf(angle_difference(cur_y, travel_yaw)) <= PI * 0.5 else wrapf(travel_yaw + PI, -PI, PI)
					var turn_rate := 20.0 if not is_on_floor() else 14.5
					chassis_visual.rotation.y = lerp_angle(cur_y, tgt_y, minf(1.0, delta * turn_rate))
			else:
				# Park the folding head across the deck, away from the front
				# roller. The omni base can strafe along the sight direction.
				var tgt_y := gimbal_yaw
				var turn_rate := 7.5
				if tunnel_fold_alpha > 0.0:
					tgt_y -= MESH_BUILDER.CadRig.PARK_HEADING * smoothstep(0.0, 0.55, tunnel_fold_alpha)
					turn_rate = 17.0
				chassis_visual.rotation.y = lerp_angle(chassis_visual.rotation.y, tgt_y, minf(1.0, delta * turn_rate))

		var c_basis := chassis_visual.global_transform.basis
		var c_fwd := Vector3(-c_basis.z.x, 0.0, -c_basis.z.z).normalized()
		var c_right := Vector3(c_basis.x.x, 0.0, c_basis.x.z).normalized()

		# 1. Realistic Inverted-Pendulum LQR Pitch Lean (wheel-leg) / Spring-Damped Suspension Pitch, Roll & Vertical Bounce!
		var is_leg_r := (archetype == "leg_infantry")
		var max_tilt := deg_to_rad(7.5 if is_leg_r else 2.2)
		var fwd_acc := clampf(horiz_acc.dot(c_fwd), -14.0, 14.0)
		# Balancing wheel-leg leans FORWARD (-x) when accelerating and BACK (+x) when braking!
		var pitch_gain := (-0.0115 if is_leg_r else 0.0048)
		var tgt_pitch := clampf(fwd_acc * pitch_gain, -max_tilt, max_tilt) if not spin_top_enabled else 0.0
		if is_leg_r and control_mode == "player":
			_susp_pitch = _legs.pitch
		else:
			_susp_pitch = lerpf(_susp_pitch, tgt_pitch, minf(1.0, delta * 14.0))
		_hit_flinch_pitch = lerpf(_hit_flinch_pitch, 0.0, minf(1.0, delta * 15.0))
		_hit_flinch_roll = lerpf(_hit_flinch_roll, 0.0, minf(1.0, delta * 15.0))
		chassis_visual.rotation.x = _susp_pitch + _hit_flinch_pitch
		# The two legs have no further compression or differential travel at
		# the lower stop. Only the four-wheel chassis rolls and springs down.
		if not is_leg_r:
			var lat_acc := clampf(horiz_acc.dot(c_right), -14.0, 14.0)
			var tgt_roll := clampf(-lat_acc * 0.0042, -max_tilt, max_tilt) if not spin_top_enabled else 0.0
			_susp_roll = lerpf(_susp_roll, tgt_roll, minf(1.0, delta * 14.0))
			chassis_visual.rotation.z = _susp_roll + _hit_flinch_roll
			_susp_y_vel += (-240.0 * _susp_y - 32.0 * _susp_y_vel) * delta
			_susp_y += _susp_y_vel * delta
			if _susp_y > 0.0:
				_susp_y = 0.0
				_susp_y_vel = minf(0.0, _susp_y_vel)
			_susp_y = maxf(_susp_y, -0.052)
			if _dead_droop_alpha <= 0.001:
				chassis_visual.position.y = _susp_y

	# 4. Muzzle flash & barrel recoil recovery
	if _muzzle_flash_timer > 0.0:
		_muzzle_flash_timer = maxf(0.0, _muzzle_flash_timer - delta)
		if _muzzle_flash_timer <= 0.0 and is_instance_valid(muzzle_flash):
			muzzle_flash.visible = false
	if _recoil_offset > 0.0002:
		_recoil_offset = lerpf(_recoil_offset, 0.0, minf(1.0, delta * 26.0))
		if is_instance_valid(barrel_visual):
			barrel_visual.position.z = _recoil_offset
	elif is_instance_valid(barrel_visual) and barrel_visual.position.z != 0.0:
		barrel_visual.position.z = 0.0

func heal_per_second(rate: float, delta: float) -> void:
	# Round the rate, carry partial ticks so healing is independent of FPS.
	_heal_remainder += roundf(rate) * delta
	var whole := floorf(_heal_remainder + 0.000001)
	hp = minf(max_hp, hp + whole)
	_heal_remainder = 0.0 if hp >= max_hp else _heal_remainder - whole

func _update_timers_and_heat(delta: float) -> void:
	if invuln_timer > 0.0:
		invuln_timer = maxf(0.0, invuln_timer - delta)
		weakened_invuln_elapsed += delta
	if buyback_boost_timer > 0.0:
		buyback_boost_timer = maxf(0.0, buyback_boost_timer - delta)
	if buyback_gun_lock_timer > 0.0:
		buyback_gun_lock_timer = maxf(0.0, buyback_gun_lock_timer - delta)
		if buyback_gun_lock_timer <= 0.000001:
			weakened = false
			buyback_gun_lock_timer = 0.0
	if remote_heal_cd > 0.0 and MatchRules.match_running:
		remote_heal_cd = maxf(0.0, remote_heal_cd - delta)
		if remote_heal_cd <= 0.000001:
			remote_heal_cd = 0.0
			if is_alive and MatchRules.is_authority():
				var gain := minf(max_hp - hp, roundf(max_hp * 0.6 * MatchRules.get_logistics_lambda(team)))
				hp += gain
				MatchRules.econ_notice.emit(robot_id, "远程回血已到账  +%d HP" % gain, true)
	if ammo_delivery_s > 0 and MatchRules.is_authority() and MatchRules.match_running:
		ammo_delivery_s = maxf(0, ammo_delivery_s - delta)
		if ammo_delivery_s <= 0.000001:
			ammo_delivery_s = 0.0
			ammo += MatchRules.REMOTE_ROUNDS
			MatchRules.econ_notice.emit(robot_id, "远程补给已到账  +100 发", true)
	if stance_cd > 0.0:
		stance_cd = maxf(0.0, stance_cd - delta)
	if jump_cd > 0.0:
		jump_cd = maxf(0.0, jump_cd - delta)
	if fire_cd > 0.0:
		fire_cd = maxf(0.0, fire_cd - delta)
	if _fire_hint_cd > 0.0:
		_fire_hint_cd = maxf(0.0, _fire_hint_cd - delta)
	if leg_spin_down_timer > 0.0:
		leg_spin_down_timer = maxf(0.0, leg_spin_down_timer - delta)
	if _wheel_spin_exit_timer > 0.0:
		_wheel_spin_exit_timer = maxf(0.0, _wheel_spin_exit_timer - delta)
	if recent_dmg_taken_2s > 0.0:
		recent_dmg_taken_2s *= exp(-delta / 2.0)
		if recent_dmg_taken_2s < 0.001:
			recent_dmg_taken_2s = 0.0
	if tunnel_cooling_timer > 0.0:
		tunnel_cooling_timer = maxf(0.0, tunnel_cooling_timer - delta)
	if crossing_def_timer > 0.0:
		crossing_def_timer = maxf(0.0, crossing_def_timer - delta)
		if crossing_def_timer <= 0.0:
			active_crossing_types.clear()

	# Official Sec 5.3.2 Respawn handling (4x speed at OWN_SUPPLY or when own base < 4000 HP)
	if not is_alive:
		if penalty.ejected:
			return
		dead_elapsed += delta
		var sup_pos := GameConfig.get_node_godot_pos("R_SUPPLY" if team == "red" else "B_SUPPLY")
		var at_sup := global_position.distance_to(sup_pos) <= 2.4
		var accel := 4.0 if (MatchRules.get_base_hp(team) < 4000.0 or at_sup) else 1.0
		respawn_timer = maxf(0.0, respawn_timer - delta * accel)
		if control_mode == "rl_ai" and MatchRules.is_authority() and respawn_timer <= 0.0:
			respawn_now(false)
		return

	time_since_combat += delta

	# Enhanced stance 15s cumulative budget drain (auto-revert to base stance + 5s CD when depleted)
	# & Official Table 5-28 normal stance 180s cumulative decay tracking
	if archetype == "tunnel_sentry":
		if stance.begins_with("enh_"):
			normal_stance_used[stance.substr(4)] += delta
			enh_budgets[stance] = maxf(0.0, float(enh_budgets[stance]) - delta)
			if float(enh_budgets[stance]) <= 0.0:
				stance = stance.substr(4) # enh_attack -> attack
				stance_cd = 5.0
		elif normal_stance_used.has(stance):
			normal_stance_used[stance] = float(normal_stance_used[stance]) + delta

	_step_heat_settlement(delta)

func get_effective_cooling_rate() -> float:
	## Official RMUC 2027 17mm effective cooling/s (Sec 5.1.4 / Table 5-28 / Sec 5.6.4.9).
	var zone_cool := 1.0
	if tunnel_cooling_timer > 0.0 and not MatchRules.buffs_suspended(team):
		zone_cool = maxf(zone_cool, 1.5)
	zone_cool = maxf(zone_cool, MatchRules.get_rune_cooling_mult(team))
	var extra_fort_cool := 0.0
	if MatchRules.is_at_own_active_fortress(self):
		extra_fort_cool = MatchRules.get_fortress_cooling_bonus(team)
	var scale := 1.0
	if archetype == "tunnel_sentry":
		var st: Dictionary = GameConfig.STANCES[stance]
		var stance_rate := float(st["cooling_mult_decayed"] if is_stance_decayed() else st["cooling_mult"])
		if stance_rate < 1.0:
			scale = 1.0 / 3.0
		else:
			zone_cool = maxf(zone_cool, stance_rate)
	var rate := maxf(cooling_rate * zone_cool, cooling_rate + extra_fort_cool) * scale
	return floorf(rate) if archetype == "tunnel_sentry" else rate

func add_shot_heat(amount: float) -> void:
	heat += amount
	if heat >= heat_limit + 100.0:
		permanent_gun_lock = true
	if heat > heat_limit:
		overheat_active = true

func _step_heat_settlement(delta: float) -> void:
	# §5.1.3. The lock latches until zero, not just until heat falls below Q0.
	if stance == "enh_attack" and archetype == "tunnel_sentry":
		heat = 0.0
	add_shot_heat(0.0)
	_heat_tick_accum += delta
	while _heat_tick_accum >= 0.1 - 0.000001:
		_heat_tick_accum -= 0.1
		heat = maxf(0.0, heat - get_effective_cooling_rate() * 0.1)
	if heat <= 0.000001:
		heat = 0.0
		overheat_active = false

func set_player_spin(pressed: bool) -> void:
	_spin_held = pressed and control_mode == "player" and not player_input_blocked and is_alive and tunnel_fold_state == "normal"
	_update_player_spin()

func face_leg_forward() -> void:
	if not cad_rig.leg or not is_alive or control_mode != "player" or player_input_blocked:
		return
	if leg_reversed and not spin_top_enabled and penalty.chassis_s <= 0.0:
		leg_reversed = false
		leg_returning = true
		_jump_buffer_timer = 0.0

func _follow_leg_heading(delta: float) -> void:
	# The CAD rear lamp is on +Z. The front is -Z even when the drive is
	# reversing. Follow the sight at rest too, independently of WASD.
	if spin_top_enabled or leg_spin_down_timer > 1.14 or penalty.chassis_s > 0.0 \
			or not is_on_floor() or climbing_step():
		_leg_yaw_rate = 0.0
		return
	var heading := chassis_visual.rotation.y
	var error := angle_difference(heading, gimbal_yaw + (PI if leg_reversed else 0.0))
	# Match follow_adjust(FRONT, BACK). Only a turn that outruns the chassis
	# can build this much lag. X holds FRONT through the entire return.
	if not leg_returning and absf(error) > LEG_SWITCH_ANGLE:
		leg_reversed = not leg_reversed
		error = angle_difference(heading, gimbal_yaw + (PI if leg_reversed else 0.0))
	var rate_limit := minf(LEG_YAW_SPEED, sqrt(2.0 * LEG_YAW_ACCEL * absf(error)))
	var rate := clampf(error * 32.0, -rate_limit, rate_limit)
	_leg_yaw_rate = move_toward(_leg_yaw_rate, rate, LEG_YAW_ACCEL * delta)
	var turn := _leg_yaw_rate * delta
	if absf(error) <= 0.0001 or (signf(turn) == signf(error) and absf(turn) >= absf(error)):
		turn = error
		_leg_yaw_rate = 0.0
	_spin_chassis(turn)
	if cos(error - turn) >= LEG_JUMP_ALIGNMENT:
		leg_returning = false

func _leg_front_ready(direction: Vector3, alignment := LEG_JUMP_ALIGNMENT) -> bool:
	var yaw := chassis_visual.rotation.y
	if leg_reversed or leg_returning or cos(yaw - gimbal_yaw) < alignment:
		return false
	var front := Vector3.FORWARD.rotated(Vector3.UP, yaw)
	if not direction.is_zero_approx() and direction.dot(front) <= 0.7:
		return false
	var motion := Vector3(velocity.x, 0, velocity.z)
	if motion.length_squared() < 0.01 or motion.normalized().dot(front) > 0.7:
		return true
	# A real front contact clips the inward velocity, leaving only the slide
	# along the riser. Do not mistake that for a strafe during the push.
	return motion.dot(front) >= -0.1 and _braced_against_step(direction, alignment)

func _update_player_spin() -> void:
	spin_top_enabled = _spin_held and tunnel_fold_state == "normal" and penalty.chassis_s <= 0.0
	if archetype != "leg_infantry":
		return
	# Shift takes priority over locomotion on the ground. Re-engaging the
	# motors cancels braking, but leaving spin still limits speed and jumps.
	spin_top_enabled = spin_top_enabled and is_on_floor() and not climbing_step() and _legs.phase == LegMotion.Phase.IDLE
	if spin_top_enabled:
		_jump_buffer_timer = 0.0
		leg_spin_down_timer = 0.0
	elif _leg_was_spinning:
		leg_spin_down_timer = 1.20
	_leg_was_spinning = spin_top_enabled

func set_rune_mode(enabled: bool) -> void:
	if not is_alive or player_input_blocked or control_mode != "player" or rune_mode == enabled:
		return
	rune_mode = enabled
	_rune_shot_pending = false
	_player_locked_target_id = ""
	_player_builtin_aim_locked = false
	_player_rune_aim_active = false
	_player_aim_fire_window_ok = true
	gimbal_yaw_rate = 0.0
	gimbal_pitch_rate = 0.0
	# Do not fire a burst on switching back while the single-shot trigger is held.
	if not enabled and Input.is_mouse_button_pressed(MOUSE_BUTTON_LEFT):
		_wait_mouse_release = true

func request_rune_shot() -> void:
	# Capture short clicks between physics ticks. A failed shot is never retried.
	if rune_mode and not _wait_mouse_release and is_alive and not player_input_blocked:
		_rune_shot_pending = true

func block_player_input(blocked: bool) -> void:
	player_input_blocked = blocked
	if blocked:
		_rune_shot_pending = false
		set_player_spin(false)
		_jump_buffer_timer = 0.0
		auto_aim_active = false
	# A click that closes a panel must not fire the gun on the following tick.
	_wait_mouse_release = Input.is_mouse_button_pressed(MOUSE_BUTTON_LEFT) or Input.is_mouse_button_pressed(MOUSE_BUTTON_RIGHT)

func _leg_drive_velocity(drive: Vector2, target: Vector2, delta: float) -> Vector2:
	if not is_on_floor() or _legs.phase == LegMotion.Phase.FLIGHT:
		return drive
	if _legs.phase == LegMotion.Phase.PUSH:
		# The wheels can drive during extension. No reverse torque mid-stroke.
		if drive.is_zero_approx() and not _leg_front_ready(Vector3(target.x, 0, target.y).normalized()):
			return drive
		# Keep normal wheel torque on the approach to a beam. Once the tires
		# leave the road, the same no-air-control rule applies to both jumps.
		var push_accel := LEG_DRIVE_ACCEL if _legs.step_ahead else 5.0
		return drive.move_toward(target, push_accel * delta) if drive.dot(target) >= drive.length_squared() else drive
	var accel := LEG_BRAKE_ACCEL if target.is_zero_approx() or drive.dot(target) < 0.0 else LEG_DRIVE_ACCEL
	if not target.is_zero_approx():
		accel = minf(accel, drive.distance_to(target) * 11.5)
	return drive.move_toward(target, accel * _legs.drive_authority() * delta)

func _drive_player(delta: float) -> void:
	var move_in := Vector2.ZERO
	if not player_input_blocked:
		if Input.is_key_pressed(KEY_W): move_in.y -= 1.0
		if Input.is_key_pressed(KEY_S): move_in.y += 1.0
		if Input.is_key_pressed(KEY_A): move_in.x -= 1.0
		if Input.is_key_pressed(KEY_D): move_in.x += 1.0

	var want_move := move_in.length_squared() > 0.001
	var space_down := Input.is_key_pressed(KEY_SPACE)
	var want_jump := space_down and not _space_held and not player_input_blocked
	_space_held = space_down
	_sync_wheel_spin_exit_state()

	var speed := _effective_speed()
	var move_dir := Vector3.ZERO
	var leg_spin_locked := (archetype == "leg_infantry" and spin_top_enabled)
	if not leg_spin_locked and want_move:
		move_in = move_in.normalized()
		var fwd := Vector3(-sin(gimbal_yaw), 0.0, -cos(gimbal_yaw))
		var right := Vector3(cos(gimbal_yaw), 0.0, -sin(gimbal_yaw))
		move_dir = (right * move_in.x - fwd * move_in.y).normalized()

	var target := Vector2(move_dir.x, move_dir.z) * speed
	var drive := Vector2(velocity.x, velocity.z)
	if cad_rig.leg and not leg_spin_locked:
		drive = _leg_drive_velocity(drive, target, delta)
	else:
		var accel_rate := 0.6
		if is_on_floor():
			accel_rate = 16.5
			if want_move and not leg_spin_locked:
				accel_rate = 15.5 if drive.length_squared() > 0.15 and drive.dot(target) < 0.0 else 11.5
		drive = drive.lerp(target, minf(1.0, delta * accel_rate))
	velocity.x = drive.x
	velocity.z = drive.y

	var leg_disabled := leg_spin_locked or penalty.chassis_s > 0.0
	var leg_motion_locked := leg_disabled or leg_spin_down_timer > 0.0 or _landing_jump_lock > 0.0 or _is_standing_on_robot()
	if cad_rig.leg:
		if leg_disabled or not _leg_front_ready(move_dir):
			_jump_buffer_timer = 0.0
		elif want_jump:
			_jump_buffer_timer = 0.12
	var can_takeoff := is_on_floor() and get_floor_normal().y >= 0.90 and _legs.phase == LegMotion.Phase.IDLE
	if not leg_motion_locked and bool(spec["can_jump"]) and _jump_buffer_timer > 0.0 and can_takeoff and jump_cd <= 0.0:
		stand_high = false
		_legs.start(stand_lift, _leg_beam_rise(move_dir), _gravity)
		_play_leg_sound(LEG_MOTOR, 0.85, lerpf(1.0, 0.82, stand_lift))
		jump_cd = 0.65
		velocity.y = 0.0
		_jump_buffer_timer = 0.0
	if _legs.phase != LegMotion.Phase.IDLE:
		_drive_leg_jump(delta, move_dir)
		return
	if not is_on_floor():
		velocity.y -= (_gravity if cad_rig.leg else (22.0 if velocity.y > 0.0 else 28.0)) * delta
	var fall_speed := -velocity.y
	_drive_chassis()
	if cad_rig.leg and is_nan(_jump_start_y):
		if is_on_floor() and fall_speed > 1.8 and not _is_standing_on_robot():
			# Driving off a ledge also loads the tires, without a powered stroke.
			_apply_leg_impact(fall_speed)
		_update_stand(delta)
		if stand_high and stand_lift >= 1.0 and move_in.y < 0.0 and not _wall_normals.is_empty() and is_on_floor() and not leg_motion_locked:
			_try_pull_up(move_dir)

func _step_player(delta: float) -> void:
	_update_player_spin()
	var prior_velocity := velocity
	var prior_height := global_position.y + stand_lift * LegMotion.TRAVEL
	var was_loading := _legs.loading_step
	if cad_rig.leg:
		_follow_leg_heading(delta)
		_legs.loading_step = false
	if climbing_step():
		_space_held = Input.is_key_pressed(KEY_SPACE)
		_pull_up(delta)
	else:
		_drive_player(delta)
	_check_tunnel_buff_crossing()

	if spin_top_enabled:
		_spin_chassis(float(spec["spin_speed"]) * delta)
	if cad_rig.leg:
		if _legs.loading_step and not was_loading:
			_play_leg_sound(LEG_CONTACT, clampf(prior_velocity.length() * 0.28, 0.20, 0.60), 1.16)
		var yaw := chassis_visual.rotation.y
		var accel := (velocity - prior_velocity).dot(Vector3.FORWARD.rotated(Vector3.UP, yaw)) / delta
		# The collision solver moves the tires. Velocity inherited by a shot
		# follows the sprung body, even while the wheels are retracting.
		_body_vertical_speed = (global_position.y + stand_lift * LegMotion.TRAVEL - prior_height) / delta
		_legs.update_pitch(delta, accel, _step_remaining > 0.0, gimbal_yaw - yaw)
		chassis_visual.rotation.x = _legs.pitch
		_sync_gimbal_rotation()

	# Auto-Aim takeover when holding RMB (external SZU bridge if present, else built-in 3D ballistic tracker!)
	var left := Input.is_mouse_button_pressed(MOUSE_BUTTON_LEFT)
	var right_button := Input.is_mouse_button_pressed(MOUSE_BUTTON_RIGHT)
	if not left and not right_button:
		_wait_mouse_release = false
	var allow_mouse := not player_input_blocked and not _wait_mouse_release
	auto_aim_active = allow_mouse and penalty.screen_s <= 0.0 and right_button and (tunnel_fold_state == "normal") and (not weakened) and (buyback_gun_lock_timer <= 0.0)
	_player_builtin_aim_locked = false
	_player_rune_aim_active = false
	var fire_pressed := _rune_shot_pending if rune_mode else left
	_rune_shot_pending = false
	if auto_aim_active and ext_aim_valid and not rune_mode:
		var wn := 22.0
		var zeta := 0.92
		var dyaw := angle_difference(gimbal_yaw, ext_aim_yaw)
		var dpitch := ext_aim_pitch - gimbal_pitch
		var yaw_acc := (wn * wn) * dyaw - (2.0 * zeta * wn) * gimbal_yaw_rate
		var pitch_acc := (wn * wn) * dpitch - (2.0 * zeta * wn) * gimbal_pitch_rate
		gimbal_yaw_rate = clampf(gimbal_yaw_rate + yaw_acc * delta, -12.5, 12.5)
		gimbal_pitch_rate = clampf(gimbal_pitch_rate + pitch_acc * delta, -9.5, 9.5)
		gimbal_yaw = wrapf(gimbal_yaw + gimbal_yaw_rate * delta, -PI, PI)
		gimbal_pitch = clampf(gimbal_pitch + gimbal_pitch_rate * delta, deg_to_rad(-28.0), deg_to_rad(44.0))
		_sync_gimbal_rotation()
		if ext_aim_fire:
			try_fire(0.002)
	elif auto_aim_active:
		_step_player_builtin_autoaim(delta)
		# Official RoboMaster operator UX: RMB = smooth auto-aim lock/track; LMB = fire (with anti-spin window gating!)
		if allow_mouse and fire_pressed:
			if rune_mode:
				try_fire(0.002)
			elif not _player_builtin_aim_locked or _player_aim_fire_window_ok:
				try_fire(0.004)
	else:
		_player_locked_target_id = ""
		_player_aim_fire_window_ok = true
		gimbal_yaw_rate = 0.0
		gimbal_pitch_rate = 0.0
		if allow_mouse and fire_pressed:
			try_fire(0.002 if rune_mode else 0.008)

func _step_rl_ai(delta: float) -> void:
	if not MatchRules.is_authority():
		return

	# Active anti-clip rescue: if physics depenetration ever pushes a robot beneath a walkable deck (outside tunnel portals),
	# immediately pop it cleanly onto the walkable deck above instead of letting it wedge underground!
	_rescue_if_embedded_under_deck()

	# Navigate toward RL spatial target or legacy node target via NavMesh (snapped to reachable mesh!)
	var has_target := rl_has_spatial_target or rl_target_node_idx >= 0
	var nav_target_pos := global_position
	if has_target:
		if rl_has_spatial_target:
			nav_target_pos = rl_spatial_target_pos
			if rl_spatial_target_pos.distance_to(_last_spatial_target_pos) > 0.20:
				_last_spatial_target_pos = rl_spatial_target_pos
				_last_nav_target_idx = -2
				nav_agent.target_position = _snap_target_to_navmesh(rl_spatial_target_pos)
		else:
			nav_target_pos = _resolve_nav_target_pos(rl_target_node_idx)
			if rl_target_node_idx != _last_nav_target_idx:
				_last_nav_target_idx = rl_target_node_idx
				_last_spatial_target_pos = Vector3(999.0, 999.0, 999.0)
				nav_agent.target_position = _snap_target_to_navmesh(nav_target_pos)
	var target_xz_dist := Vector2(nav_target_pos.x - global_position.x, nav_target_pos.z - global_position.z).length() if has_target else 0.0
	var target_dy := absf(nav_target_pos.y - global_position.y) if has_target else 0.0
	var cur_rm_pos := GameConfig.godot_to_rm(global_position)
	var on_mid_step := _is_on_intermediate_step(cur_rm_pos)
	# Tight 0.14m elevation match + NEVER treat an intermediate 1st-tier step as an arrived hold spot!
	var truly_arrived := has_target and (not on_mid_step) and target_xz_dist <= 0.65 and target_dy <= 0.14

	# Spin-top state & Wheel-Leg 1.20s mechanical spin-down lockout:
	# - 2-wheel-leg (leg_infantry): spins ONLY while stationary & dueling on floor; leaving spin starts 1.20s lockout!
	# - 4-wheel (tunnel_sentry / tunnel_infantry): moves, chases, retreats AND shoots while spinning!
	var in_active_duel := (not _ai_visible_enemies.is_empty() and _ai_closest_enemy_dist <= 5.2) or (time_since_combat < 2.2)
	var leg_holding_spin := false
	if archetype == "leg_infantry":
		if leg_spin_down_timer > 0.0:
			spin_top_enabled = false
			_leg_was_spinning = false
		else:
			if spin_top_enabled:
				_leg_was_spinning = true
			var want_move_far := has_target and (target_xz_dist > 0.70 or target_dy > 0.14)
			var want_leave_spin := on_mid_step or want_move_far or (not is_on_floor()) or weakened or (_ai_vault_timer > 0.0) or (_ai_unstuck_timer > 0.0) or (not in_active_duel)
			if want_leave_spin:
				if _leg_was_spinning:
					spin_top_enabled = false
					_leg_was_spinning = false
					leg_spin_down_timer = 1.20
				else:
					spin_top_enabled = false
			else:
				var cur_hspd := Vector2(velocity.x, velocity.z).length()
				if _leg_was_spinning or cur_hspd < 0.25:
					spin_top_enabled = true
					_leg_was_spinning = true
					leg_holding_spin = true
				else:
					spin_top_enabled = false

	var desired_dir := Vector3.ZERO
	var next_pt := global_position
	if leg_holding_spin:
		velocity.x = 0.0
		velocity.z = 0.0
		_spin_chassis(float(spec["spin_speed"]) * 0.85 * delta)
	elif _ai_vault_timer > 0.0:
		_ai_vault_timer = maxf(0.0, _ai_vault_timer - delta)
		desired_dir = _ai_vault_dir
		var v_spd := (_effective_speed() * 0.72) if (not is_on_floor() and velocity.y > 1.2) else (_effective_speed() * 1.15)
		velocity.x = lerpf(velocity.x, desired_dir.x * v_spd, minf(1.0, delta * 10.0))
		velocity.z = lerpf(velocity.z, desired_dir.z * v_spd, minf(1.0, delta * 10.0))
		if _ai_vault_timer <= 0.0:
			_last_nav_target_idx = -2 # Re-query NavMesh cleanly from far side of tunnel!
			_last_spatial_target_pos = Vector3(999.0, 999.0, 999.0)
	elif _ai_unstuck_timer > 0.0:
		_ai_unstuck_timer = maxf(0.0, _ai_unstuck_timer - delta)
		if _ai_unstuck_dir.length_squared() <= 0.01 or not _is_strafe_step_safe(_ai_unstuck_dir):
			var repick := _pick_safe_unstuck_dir(Vector3(nav_target_pos.x - global_position.x, 0.0, nav_target_pos.z - global_position.z))
			if repick.length_squared() > 0.01:
				_ai_unstuck_dir = repick
		if _ai_unstuck_dir.length_squared() > 0.01:
			desired_dir = _ai_unstuck_dir
			var u_spd := _effective_speed() * (0.85 if _is_strafe_step_safe(_ai_unstuck_dir) else 0.55)
			velocity.x = lerpf(velocity.x, desired_dir.x * u_spd, minf(1.0, delta * 10.0))
			velocity.z = lerpf(velocity.z, desired_dir.z * u_spd, minf(1.0, delta * 10.0))
		else:
			_ai_unstuck_timer = 0.0
			velocity.x = lerpf(velocity.x, 0.0, minf(1.0, delta * 12.0))
			velocity.z = lerpf(velocity.z, 0.0, minf(1.0, delta * 12.0))
		if _ai_unstuck_timer <= 0.0:
			_last_nav_target_idx = -2
			_last_spatial_target_pos = Vector3(999.0, 999.0, 999.0)
			ai_stuck_timer = 0.0
			ai_last_pos = global_position
	elif on_mid_step:
		# NEVER dwell/stand on a narrow 1st-tier intermediate step (2-tier Highland or Vantage stairs)!
		# Immediately either climb straight up onto the upper deck (for wheel-leg climbing up) or exit down onto flat ground.
		var want_up := bool(spec["can_jump"]) and has_target and (nav_target_pos.y > global_position.y + 0.08)
		desired_dir = _compute_intermediate_step_exit_dir(cur_rm_pos, want_up)
		var step_spd := _effective_speed() * 1.05
		velocity.x = lerpf(velocity.x, desired_dir.x * step_spd, minf(1.0, delta * 12.0))
		velocity.z = lerpf(velocity.z, desired_dir.z * step_spd, minf(1.0, delta * 12.0))
		if want_up and is_on_floor() and jump_cd <= 0.0 and leg_spin_down_timer <= 0.0 and not spin_top_enabled:
			_begin_ai_jump(3.60, 0.65)
			velocity.x = desired_dir.x * _effective_speed() * 0.90
			velocity.z = desired_dir.z * _effective_speed() * 0.90
			_ai_wall_block_time = 0.0
	elif has_target:
		if not nav_agent.is_navigation_finished():
			next_pt = nav_agent.get_next_path_position()
			var diff := next_pt - global_position
			diff.y = 0.0
			if diff.length() <= 0.08 and not truly_arrived:
				diff = Vector3(nav_target_pos.x - global_position.x, 0.0, nav_target_pos.z - global_position.z)
			if diff.length() > 0.08:
				desired_dir = _apply_local_robot_avoidance(diff.normalized())
				var spd := _effective_speed()
				velocity.x = lerpf(velocity.x, desired_dir.x * spd, minf(1.0, delta * 5.2))
				velocity.z = lerpf(velocity.z, desired_dir.z * spd, minf(1.0, delta * 5.2))
			else:
				velocity.x = lerpf(velocity.x, 0.0, minf(1.0, delta * 6.5))
				velocity.z = lerpf(velocity.z, 0.0, minf(1.0, delta * 6.5))
		elif not truly_arrived:
			# Premature NavMesh finish while still far from target: steer directly with local avoidance & keep stuck-recovery active!
			var raw_to := Vector3(nav_target_pos.x - global_position.x, 0.0, nav_target_pos.z - global_position.z)
			if raw_to.length() > 0.08:
				desired_dir = _apply_local_robot_avoidance(raw_to.normalized())
				var fb_spd := _effective_speed() * 0.85
				velocity.x = lerpf(velocity.x, desired_dir.x * fb_spd, minf(1.0, delta * 5.2))
				velocity.z = lerpf(velocity.z, desired_dir.z * fb_spd, minf(1.0, delta * 5.2))
			else:
				# Same XZ but wrong elevation (e.g. target on highland while robot is on ground): force snapped NavMesh re-query!
				nav_agent.target_position = _snap_target_to_navmesh(nav_target_pos)
				velocity.x = lerpf(velocity.x, 0.0, minf(1.0, delta * 6.5))
				velocity.z = lerpf(velocity.z, 0.0, minf(1.0, delta * 6.5))
		else:
			# Arrived at macro anchor: first enforce RMUC anti-ramming standoff (>=1.65m from alive enemy robots!)
			# so Sentry/Infantry NEVER rub chassis-to-chassis in point-blank blindspots or commit ramming fouls!
			var standoff_dir := _compute_enemy_standoff_dir()
			if standoff_dir.length_squared() > 0.01:
				var so_spd := _effective_speed() * 0.78
				velocity.x = lerpf(velocity.x, standoff_dir.x * so_spd, minf(1.0, delta * 10.0))
				velocity.z = lerpf(velocity.z, standoff_dir.z * so_spd, minf(1.0, delta * 10.0))
			else:
				# Selectively decide between rock-steady Anchor Hold vs edge-safe Open-Duel Micro-Strafe!
				var anchor_pos := nav_target_pos
				var anchor_offset := Vector3(anchor_pos.x - global_position.x, 0.0, anchor_pos.z - global_position.z)
				var use_strafe := _can_use_tactical_strafe(anchor_pos)
				if use_strafe:
					_ai_strafe_timer -= delta
					if _ai_strafe_timer <= 0.0:
						_ai_strafe_dir = -_ai_strafe_dir
						_ai_strafe_timer = randf_range(1.10, 1.80)
					var duel_enemy: Node3D = _get_locked_or_primary_enemy()
					if is_instance_valid(duel_enemy):
						var to_e: Vector3 = duel_enemy.global_position - global_position
						to_e.y = 0.0
						if to_e.length_squared() > 0.04:
							var fwd_e := to_e.normalized()
							var side_e := Vector3(-fwd_e.z, 0.0, fwd_e.x) * _ai_strafe_dir
							# Tighter tether (<=0.45m) on objective zones so weaving NEVER steps off Highland/Outpost/Buff!
							var max_tether := 0.45 if _is_objective_hold_anchor() else 0.70
							var radial_pull := Vector3.ZERO
							if anchor_offset.length() > max_tether:
								radial_pull = anchor_offset.normalized() * 0.90
							var micro_dir := (side_e * 0.72 + radial_pull).normalized()
							if not _is_strafe_step_safe(micro_dir):
								_ai_strafe_dir = -_ai_strafe_dir
								micro_dir = (-side_e * 0.72 + radial_pull).normalized()
							if _is_strafe_step_safe(micro_dir):
								var m_spd := _effective_speed() * 0.46
								velocity.x = lerpf(velocity.x, micro_dir.x * m_spd, minf(1.0, delta * 8.0))
								velocity.z = lerpf(velocity.z, micro_dir.z * m_spd, minf(1.0, delta * 8.0))
							else:
								velocity.x = lerpf(velocity.x, 0.0, minf(1.0, delta * 12.0))
								velocity.z = lerpf(velocity.z, 0.0, minf(1.0, delta * 12.0))
				elif anchor_offset.length() > 0.32 and _is_objective_hold_anchor():
					# Gently re-center onto Fortress / Outpost / Buff / Vantage center if nudged by collisions!
					var recenter_dir := _apply_local_robot_avoidance(anchor_offset.normalized())
					var r_spd := _effective_speed() * 0.55
					velocity.x = lerpf(velocity.x, recenter_dir.x * r_spd, minf(1.0, delta * 10.0))
					velocity.z = lerpf(velocity.z, recenter_dir.z * r_spd, minf(1.0, delta * 10.0))
				else:
					velocity.x = lerpf(velocity.x, 0.0, minf(1.0, delta * 12.0))
					velocity.z = lerpf(velocity.z, 0.0, minf(1.0, delta * 12.0))
	else:
		velocity.x = lerpf(velocity.x, 0.0, minf(1.0, delta * 12.0))
		velocity.z = lerpf(velocity.z, 0.0, minf(1.0, delta * 12.0))

	if not is_on_floor():
		velocity.y -= (22.0 if velocity.y > 0.0 else 28.0) * delta
		_ai_wall_block_time = 0.0
		# Mild ballistic arc control ONLY for wheel-leg vaults; wheeled/tunnel cars keep pure ballistic inertia!
		if bool(spec["can_jump"]) and desired_dir.length_squared() > 0.25:
			var air_spd := (_effective_speed() * 0.72) if velocity.y > 1.0 else (_effective_speed() * 0.95)
			velocity.x = lerpf(velocity.x, desired_dir.x * air_spd, minf(1.0, delta * 3.0))
			velocity.z = lerpf(velocity.z, desired_dir.z * air_spd, minf(1.0, delta * 3.0))
	else:
		_try_ai_step_jump(delta, desired_dir, next_pt)
	var pos_before_move := global_position
	_drive_chassis()
	_ai_prev_pos = pos_before_move
	_check_tunnel_buff_crossing()

	# Sustained 0.60s lateral unstuck recovery: runs whenever target is NOT truly arrived (even if NavMesh prematurely finished!)
	var in_leg_lockout := (archetype == "leg_infantry" and (spin_top_enabled or leg_spin_down_timer > 0.0))
	if has_target and not truly_arrived and _ai_vault_timer <= 0.0 and _ai_unstuck_timer <= 0.0 and not in_leg_lockout:
		ai_stuck_timer += delta
		if ai_stuck_timer >= 0.75:
			var moved_xz := Vector2(global_position.x - ai_last_pos.x, global_position.z - ai_last_pos.z).length()
			if moved_xz < 0.16:
				var did_vault := false
				if bool(spec["can_jump"]) and is_on_floor() and jump_cd <= 0.0 and leg_spin_down_timer <= 0.0 and not spin_top_enabled and desired_dir.length_squared() > 0.25:
					if _can_climb_ahead(desired_dir, 0.72):
						_begin_ai_jump(float(spec["jump_velocity"]), 0.85)
						velocity.x = desired_dir.x * _effective_speed() * 0.90
						velocity.z = desired_dir.z * _effective_speed() * 0.90
						did_vault = true
				if not did_vault:
					var escape_dir := _pick_safe_unstuck_dir(desired_dir)
					if escape_dir.length_squared() > 0.01:
						_ai_unstuck_dir = escape_dir
						_ai_unstuck_timer = 0.60
					else:
						# Corner/robot jam fallback: reverse gently away from blockage and force NavMesh re-snap!
						var rev_dir := -desired_dir.normalized() if desired_dir.length_squared() > 0.01 else Vector3(randf_range(-1.0, 1.0), 0.0, randf_range(-1.0, 1.0)).normalized()
						_ai_unstuck_dir = rev_dir
						_ai_unstuck_timer = 0.35
						_last_nav_target_idx = -2
						_last_spatial_target_pos = Vector3(999.0, 999.0, 999.0)
			ai_stuck_timer = 0.0
			ai_last_pos = global_position
	elif in_leg_lockout or truly_arrived:
		ai_stuck_timer = 0.0
		ai_last_pos = global_position

	# 4-wheel vehicles (tunnel_sentry / tunnel_infantry): spin during active robot duels/incoming fire or when stationary holding defense!
	# Never waste 48% linear speed spinning out of combat or shake chassis while sniping an unmanned Outpost!
	if archetype != "leg_infantry":
		var in_robot_duel := (not _ai_visible_enemies.is_empty() and _ai_closest_enemy_dist <= 7.2) or (recent_dmg_taken_2s > 0.5)
		var hold_def_spin := (archetype == "tunnel_sentry" and truly_arrived and stance in ["defense", "enh_defense"] and _ai_active_target_kind != "outpost")
		var want_spin := penalty.chassis_s <= 0.0 and tunnel_fold_state == "normal" and (in_robot_duel or hold_def_spin)
		spin_top_enabled = want_spin
		_sync_wheel_spin_exit_state()
		if want_spin:
			_spin_chassis(float(spec["spin_speed"]) * 0.78 * delta)

	# 250 Hz Isomorphic Real Auto-Aim for EVERY AI robot (locked while Weakened, buyback 3s invuln, folding in tunnel, or fire_intent == interact!)
	if not weakened and buyback_gun_lock_timer <= 0.0 and tunnel_fold_state == "normal" and rl_fire_intent != "interact":
		_step_ai_isomorphic_autoaim(delta)

func _is_objective_hold_anchor() -> bool:
	if not rl_has_spatial_target and rl_target_node_idx >= 0 and rl_target_node_idx < GameConfig.nodes.size():
		var nid: String = str(GameConfig.nodes[rl_target_node_idx].get("id", ""))
		if nid in ["R_FORTRESS", "B_FORTRESS", "R_OUTPOST", "B_OUTPOST", "R_CENTRAL_BUFF", "B_CENTRAL_BUFF", "R_VANTAGE", "B_VANTAGE"]:
			return true
	# Physical XZ + elevation proximity to objective hold anchors (works for both spatial and node targets!)
	var rm_z: float = GameConfig.godot_to_rm(global_position).z
	for f_id in ["R_FORTRESS", "B_FORTRESS"]:
		var fpos := GameConfig.get_node_godot_pos(f_id)
		if Vector2(global_position.x - fpos.x, global_position.z - fpos.z).length() <= 1.55:
			return true
	if rm_z >= 0.28:
		for h_id in ["R_OUTPOST", "B_OUTPOST", "R_CENTRAL_BUFF", "B_CENTRAL_BUFF"]:
			var hpos := GameConfig.get_node_godot_pos(h_id)
			if Vector2(global_position.x - hpos.x, global_position.z - hpos.z).length() <= 1.75:
				return true
	if rm_z >= 0.60:
		for v_id in ["R_VANTAGE", "B_VANTAGE"]:
			var vpos := GameConfig.get_node_godot_pos(v_id)
			if Vector2(global_position.x - vpos.x, global_position.z - vpos.z).length() <= 1.75:
				return true
	return false

func _can_use_tactical_strafe(_anchor_pos: Vector3) -> bool:
	## Edge-safe tethered micro-weaving for 4-wheel robots during active combat/siege so they stay lively
	## instead of freezing like statues; stays strictly rock-steady on narrow Fortress platforms & on stationary-spin wheel-leg!
	if weakened or rl_fire_intent == "interact" or not is_on_floor():
		return false
	if _ai_visible_enemies.is_empty() or (_ai_closest_enemy_dist > 7.2 and time_since_combat > 2.5):
		return false
	# Keep rock-steady on narrow Fortress hex platform so continuous 10s breach never slips off!
	for f_id in ["R_FORTRESS", "B_FORTRESS"]:
		var fpos := GameConfig.get_node_godot_pos(f_id)
		if Vector2(global_position.x - fpos.x, global_position.z - fpos.z).length() <= 1.45:
			return false
	# Wheel-leg holds stationary spin-top when dueling instead of micro-strafing!
	if archetype == "leg_infantry":
		return false
	return true

func _compute_enemy_standoff_dir() -> Vector3:
	## Official RMUC anti-ramming & 3D auto-aim clearance: if an alive enemy robot on the same elevation
	## is within < 1.65m, smoothly back/orbit out to clean shooting distance (~1.85m) without stepping off cliffs!
	if not is_on_floor() or weakened:
		return Vector3.ZERO
	var push := Vector3.ZERO
	for other in MatchRules.get_all_robots():
		if not is_instance_valid(other) or other == self or not other.is_alive or other.team == team:
			continue
		if absf(other.global_position.y - global_position.y) > 0.55:
			continue
		var from_e := Vector3(global_position.x - other.global_position.x, 0.0, global_position.z - other.global_position.z)
		var dist := from_e.length()
		if dist >= 1.65 or dist < 0.001:
			continue
		var away_n := from_e / dist
		var tan_n := Vector3(-away_n.z, 0.0, away_n.x)
		var w := clampf((1.65 - dist) / 0.85, 0.25, 1.40)
		push += (away_n * 0.90 + tan_n * 0.35) * w
	if push.length_squared() < 1e-4:
		return Vector3.ZERO
	var p_n := push.normalized()
	if _is_strafe_step_safe(p_n):
		return p_n
	var left_n := Vector3(p_n.z, 0.0, -p_n.x)
	var right_n := Vector3(-p_n.z, 0.0, p_n.x)
	for cand in [(p_n + right_n).normalized(), (p_n + left_n).normalized(), right_n, left_n]:
		if _is_strafe_step_safe(cand):
			return cand
	return Vector3.ZERO

func _apply_local_robot_avoidance(base_dir: Vector3) -> Vector3:
	## Deterministic right-hand tangential separation + RMUC anti-ramming enemy buffer (1.70m enemy, 1.10m ally),
	## verified with _is_strafe_step_safe to avoid cliffs and solid structures.
	if base_dir.length_squared() < 0.01 or not is_on_floor():
		return base_dir
	var avoid_vec := Vector3.ZERO
	for other in MatchRules.get_all_robots():
		if not is_instance_valid(other) or other == self or not other.is_alive:
			continue
		if absf(other.global_position.y - global_position.y) > 0.55:
			continue
		var to_other := Vector3(other.global_position.x - global_position.x, 0.0, other.global_position.z - global_position.z)
		var dist := to_other.length()
		var is_enemy: bool = (other.team != team)
		var min_sep: float = 1.70 if is_enemy else 1.10
		if dist >= min_sep or dist < 0.001:
			continue
		var to_other_n := to_other / dist
		# For enemies within 1.40m, ALWAYS push away even if not moving directly toward them (anti-ramming!)
		if (not is_enemy or dist > 1.40) and to_other_n.dot(base_dir) <= 0.15:
			continue
		var strength := clampf((min_sep - dist) / (min_sep * 0.55), 0.0, 1.0) * (1.45 if is_enemy else 1.15)
		var right_tan := Vector3(-to_other_n.z, 0.0, to_other_n.x)
		avoid_vec += right_tan * strength
		var repel_r := 1.45 if is_enemy else 0.65
		if dist < repel_r:
			avoid_vec -= to_other_n * (clampf((repel_r - dist) / maxf(0.20, repel_r * 0.55), 0.0, 1.0) * (1.35 if is_enemy else 0.45))
	if avoid_vec.length_squared() < 1e-4:
		return base_dir
	var cand := (base_dir + avoid_vec).normalized()
	if _is_strafe_step_safe(cand):
		return cand
	var cand_half := (base_dir + avoid_vec * 0.5).normalized()
	if _is_strafe_step_safe(cand_half):
		return cand_half
	var cand_pure := avoid_vec.normalized()
	if _is_strafe_step_safe(cand_pure):
		return cand_pure
	var cand_alt := (base_dir - avoid_vec).normalized()
	if _is_strafe_step_safe(cand_alt):
		return cand_alt
	return base_dir

func _pick_safe_unstuck_dir(desired_dir: Vector3) -> Vector3:
	## Pick a deterministic safe lateral/right-tangent escape direction verified with _is_strafe_step_safe.
	var ref_fwd := Vector3.ZERO
	var nearest_d := 1.25
	for other in MatchRules.get_all_robots():
		if not is_instance_valid(other) or other == self or not other.is_alive:
			continue
		if absf(other.global_position.y - global_position.y) > 0.55:
			continue
		var to_o := Vector3(other.global_position.x - global_position.x, 0.0, other.global_position.z - global_position.z)
		var d := to_o.length()
		if d > 0.01 and d < nearest_d:
			nearest_d = d
			ref_fwd = to_o / d
	if ref_fwd.length_squared() < 0.01:
		ref_fwd = desired_dir.normalized() if desired_dir.length_squared() > 0.01 else Vector3(-sin(gimbal_yaw), 0.0, -cos(gimbal_yaw))
	var right_tan := Vector3(-ref_fwd.z, 0.0, ref_fwd.x).normalized()
	var cands := [
		right_tan,
		(ref_fwd * 0.5 + right_tan * 0.866).normalized(),
		(-ref_fwd * 0.5 + right_tan * 0.866).normalized(),
		-right_tan,
		(-ref_fwd * 0.5 - right_tan * 0.866).normalized(),
		-ref_fwd,
	]
	for c in cands:
		if _is_strafe_step_safe(c):
			return c
	return Vector3.ZERO

func _is_on_intermediate_step(rm_pos: Vector3) -> bool:
	## Exact 1:1 check for intermediate 1st-tier steps where NO robot should ever stand/hold:
	## 1) Red & Blue Central Highland 2-tier 1st step (z=0.20m narrow shelf between ground z=0 and highland z=0.30)
	## 2) Red & Blue High Vantage intermediate stair treads (z=0.40m / 0.60m between base z=0.20 and top z=0.80)
	for flip in [false, true]:
		var px: float = (28.0 - rm_pos.x) if flip else rm_pos.x
		var py: float = (15.0 - rm_pos.y) if flip else rm_pos.y
		if rm_pos.z >= 0.11 and rm_pos.z <= 0.28:
			if px >= 9.05 and px <= 10.22 and py >= 5.10 and py <= 9.65:
				return true
		if rm_pos.z >= 0.28 and rm_pos.z <= 0.72:
			if px >= 0.10 and px <= 3.25 and py >= 10.10 and py <= 13.70:
				return true
	return false

func _compute_intermediate_step_exit_dir(rm_pos: Vector3, want_up: bool) -> Vector3:
	## Deterministic horizontal exit vector in Godot XZ space to clear an intermediate step immediately!
	# 1. Central Highland 2-tier 1st step (Red West x~9.6, Blue East x~18.4)
	if rm_pos.x < 11.0 and rm_pos.y >= 5.0 and rm_pos.y <= 9.8:
		return Vector3(1.0, 0.0, 0.0) if want_up else Vector3(-1.0, 0.0, 0.0)
	if rm_pos.x > 17.0 and rm_pos.y >= 5.2 and rm_pos.y <= 10.0:
		return Vector3(-1.0, 0.0, 0.0) if want_up else Vector3(1.0, 0.0, 0.0)
	# 2. High Vantage intermediate stair treads (toward vantage center (1.4, 12.2) / (26.6, 2.8) if up, away if down)
	var vc := GameConfig.rm_to_godot(1.4, 12.2, 0.8) if rm_pos.x < 14.0 else GameConfig.rm_to_godot(26.6, 2.8, 0.8)
	var v := Vector3(vc.x - global_position.x, 0.0, vc.z - global_position.z)
	if v.length_squared() < 0.01:
		v = Vector3(1.0, 0.0, 0.0)
	return v.normalized() if want_up else -v.normalized()

func _snap_target_to_navmesh(raw_pos: Vector3) -> Vector3:
	## Snap an RL spatial target onto the closest REACHABLE point on this robot's NavMesh layers.
	var nav_map: RID = nav_agent.get_navigation_map()
	if not nav_map.is_valid():
		return raw_pos
	var snapped := NavigationServer3D.map_get_closest_point(nav_map, raw_pos)
	if snapped.distance_to(raw_pos) > 3.0:
		return raw_pos
	var cur_snap := NavigationServer3D.map_get_closest_point(nav_map, global_position)
	var path := NavigationServer3D.map_get_path(nav_map, cur_snap, snapped, true, nav_agent.navigation_layers)
	if not path.is_empty():
		return path[path.size() - 1]
	return snapped

func _is_near_any_portal_2d(rm_xy: Vector2) -> bool:
	for off in [Vector2.ZERO, Vector2(0.20, 0.0), Vector2(-0.20, 0.0), Vector2(0.0, 0.20), Vector2(0.0, -0.20)]:
		if GameConfig.Field.in_portal(rm_xy + off):
			return true
	return false

func _rescue_if_embedded_under_deck() -> void:
	## ONLY rescue a robot if it has genuinely clipped BELOW the arena floor PVC (rm.z < -0.08m).
	## Never teleport a grounded tunnel car up onto Central Highland decks or steps!
	if not is_alive or _ai_vault_timer > 0.0:
		return
	var rm := GameConfig.godot_to_rm(global_position)
	if rm.z >= -0.08:
		return
	if _is_near_any_portal_2d(Vector2(rm.x, rm.y)):
		return
	global_position.y = GameConfig.Field.ground(rm.y) + 0.04
	velocity.y = maxf(0.0, velocity.y)
	_last_nav_target_idx = -2
	_last_spatial_target_pos = Vector3(999.0, 999.0, 999.0)

func _is_standing_on_robot() -> bool:
	for i in range(get_slide_collision_count()):
		var col := get_slide_collision(i)
		if col == null:
			continue
		var collider := col.get_collider()
		if collider is CharacterBody3D and collider != self and col.get_normal().y > 0.45:
			return true
	return false

func toggle_stand() -> void:
	if cad_rig.leg and is_alive and control_mode == "player" and not player_input_blocked \
			and not climbing_step() and _legs.phase == LegMotion.Phase.IDLE and is_nan(_jump_start_y) and penalty.chassis_s <= 0.0:
		stand_high = not stand_high

func climbing_step() -> bool:
	return _step_distance > 0.0

func _reset_stand() -> void:
	stand_high = false
	stand_lift = 0.0
	leg_lift = 0.0
	_step_distance = 0.0
	_step_remaining = 0.0

func _reset_leg_motion() -> void:
	_legs = LegMotion.new()
	_body_vertical_speed = 0.0
	_previous_sight_offset = 0.0
	_lip_drive = Vector3.ZERO

func _update_stand(delta: float) -> void:
	if penalty.chassis_s > 0.0:
		stand_high = false
	var target := 1.0 if stand_high else 0.0
	var next := move_toward(stand_lift, target, delta / 0.22)
	if next > stand_lift:
		var up := Vector3.UP * ((next - stand_lift) * MESH_BUILDER.CadRig.LEG_TRAVEL)
		if not is_on_floor() or test_move(global_transform, up, null, 0.001):
			return
	stand_lift = next
	leg_lift = next

func _try_pull_up(forward: Vector3) -> void:
	# The physical hull has already struck a riser. Confirm a flat tread
	# behind the contact and enough room for the whole car to clear the lip.
	if not _leg_front_ready(forward, LEG_STEP_ALIGNMENT) or get_floor_normal().y < 0.95:
		return
	var space := get_world_3d().direct_space_state
	# Once drive into a wall is clipped, slide contacts can disappear between
	# ticks. The persistent static normals are rechecked by _update_wall_contacts.
	for wall in _wall_normals:
		if not _faces_step(wall, forward, LEG_STEP_ALIGNMENT):
			continue
		# Pull the axle across the contacted face. Projecting along the sight
		# can miss the tread at an oblique approach near a tapered edge.
		var pull_dir := -Vector3(wall.x, 0, wall.y)
		var distance := chassis_half_size.dot(wall.abs()) + safe_margin + 0.055
		var point := global_position + pull_dir * distance
		var hit := space.intersect_ray(PhysicsRayQueryParameters3D.create(
			point + Vector3.UP * 0.32, point + Vector3.UP * 0.055, 1))
		if hit.is_empty() or not hit.collider is StaticBody3D or hit.normal.y < 0.95:
			continue
		# Allow the 200 mm field step with the 194.5 mm linkage stroke.
		var height: float = hit.position.y - global_position.y + safe_margin
		if height < LEG_STEP_MIN_RISE or height > MESH_BUILDER.CadRig.LEG_TRAVEL + 0.020:
			continue
		var rise := Vector3.UP * (height + 0.009)
		if test_move(global_transform, rise, null, 0.001) or test_move(global_transform.translated(rise), pull_dir * distance, null, 0.001):
			continue
		# As on the 20 cm climb profile, drive the nose into the step and
		# wait for measured body pitch before commanding leg retraction.
		if _legs.pitch > LegMotion.STEP_TRIGGER:
			_legs.loading_step = true
			return
		stand_high = false
		_step_height = rise.y
		_step_remaining = rise.y
		_step_forward = pull_dir
		_step_distance = distance
		_jump_buffer_timer = 0.0
		velocity = Vector3.ZERO
		return

func _pull_up(delta: float) -> void:
	# Pull the wheels up to the bumper, then roll the axle just over the
	# edge. Both phases use real collision sweeps, including moving traffic.
	if penalty.chassis_s > 0.0:
		_reset_stand()
		return
	if _step_remaining > 0.0:
		var dy := minf(_step_remaining, 1.8 * delta)
		if move_and_collide(Vector3.UP * dy, false, 0.001):
			_reset_stand()
			return
		_step_remaining -= dy
		stand_lift = _step_remaining / _step_height
		leg_lift = stand_lift
		if _step_remaining <= 0.0:
			_play_leg_sound(LEG_STOP, 0.48, 0.94)
		return
	var speed := minf(_effective_speed(), _step_distance / delta)
	velocity = _step_forward * speed
	_drive_chassis()
	_step_distance = maxf(0.0, _step_distance - speed * delta)
	if is_on_wall() or _step_distance < 0.0001:
		_step_distance = 0.0
		apply_floor_snap()

func _begin_ai_jump(speed: float, cooldown: float) -> void:
	stand_high = false
	jump_cd = cooldown
	_jump_start_y = global_position.y
	velocity.y = speed

func _play_leg_sound(clip: AudioStream, gain: float, rate: float) -> void:
	# Local driver feedback only. The suspension stop overlaps the tire hit.
	if not AppSettings.leg_sounds or DisplayServer.get_name() == "headless" or gain <= 0.0:
		return
	if control_mode != "player" or not (cam_fpv.current or cam_tpv.current):
		return
	var voice := AudioStreamPlayer.new()
	voice.stream = clip
	voice.volume_db = linear_to_db(gain)
	voice.pitch_scale = rate
	voice.finished.connect(voice.queue_free)
	add_child(voice)
	voice.play()

func _apply_leg_impact(fall_speed: float) -> void:
	var strength := _legs.impact(fall_speed)
	_play_leg_sound(LEG_CONTACT, 0.88 * strength, lerpf(1.14, 0.96, strength))
	var retained := 1.0 - LEG_IMPACT_SPEED_LOSS * strength
	velocity.x *= retained
	velocity.z *= retained

func _faces_step(wall: Vector2, direction: Vector3, alignment: float) -> bool:
	var yaw := chassis_visual.rotation.y
	return wall.dot(Vector2(sin(yaw), cos(yaw))) >= alignment \
		and (direction.is_zero_approx() or -wall.dot(Vector2(direction.x, direction.z)) >= alignment)

func _braced_against_step(direction: Vector3, alignment := LEG_JUMP_ALIGNMENT) -> bool:
	for wall in _wall_normals:
		if _faces_step(wall, direction, alignment):
			return true
	return false

func _leg_beam_rise(direction: Vector3) -> float:
	# Select the stronger push only when driving into a tunnel mouth.
	if direction.is_zero_approx():
		return 0.0
	var p := GameConfig.godot_to_rm(global_position)
	var pos := Vector2(p.x, p.y)
	var drive := Vector2(direction.x, -direction.z)
	for portal in GameConfig.Field.PORTALS:
		var center := GameConfig.Field.side(portal.p, p.y > GameConfig.Field.SIZE.y * 0.5)
		var width_axis: Vector2 = portal.across
		var offset := pos - center
		if absf(offset.dot(width_axis)) > 0.4:
			continue
		var normal := width_axis.orthogonal()
		var depth := offset.dot(normal)
		if absf(depth) <= portal.depth * 0.5 or absf(depth) > LEG_BEAM_APPROACH:
			continue
		normal *= signf(depth)
		if not _faces_step(Vector2(normal.x, -normal.y), direction, LEG_JUMP_ALIGNMENT):
			continue
		var target := pos + drive * (absf(depth) / -drive.dot(normal))
		if absf((target - center).dot(width_axis)) > 0.4:
			continue
		# Probe down through the roof. A horizontal step ray can pass above
		# or below the thin beam. The approach may descend to the tunnel floor.
		var underside := GameConfig.rm_to_godot(target.x, target.y, portal.soffit)
		if global_position.y >= underside.y:
			continue
		var query := PhysicsRayQueryParameters3D.create(underside + Vector3.UP * 0.22, underside - Vector3.UP * 0.01, 1)
		var hit := get_world_3d().direct_space_state.intersect_ray(query)
		if hit.is_empty() or hit.normal.y < 0.95 or not hit.collider is StaticBody3D:
			continue
		var road := GameConfig.rm_to_godot(target.x, target.y, portal.floor)
		var rise: float = hit.position.y - minf(road.y, global_position.y - safe_margin)
		if rise >= 0.24 and rise <= 0.45:
			return rise
	return 0.0

func _drive_leg_jump(delta: float, move_dir: Vector3) -> void:
	match _legs.phase:
		LegMotion.Phase.PUSH:
			var braced := _braced_against_step(move_dir)
			_drive_chassis()
			_legs.push(delta)
			var rise := (_legs.lift - stand_lift) * LegMotion.TRAVEL
			if not is_on_floor() or penalty.chassis_s > 0.0 or not _leg_front_ready(Vector3.ZERO) \
					or (rise > 0.0 and test_move(global_transform, Vector3.UP * rise, null, 0.001)):
				# No thrust after rolling off an edge or hitting a low ceiling.
				_reset_leg_motion()
				return
			if _legs.phase == LegMotion.Phase.FLIGHT:
				_play_leg_sound(LEG_STOP, 0.40, 1.15)
				braced = braced or _braced_against_step(move_dir)
				if not move_dir.is_zero_approx() and _leg_front_ready(move_dir) \
						and (_legs.step_ahead or _can_climb_ahead(move_dir, 0.48, braced)):
					_legs.step_ahead = true
					# Only a roller bearing against the riser can push off from
					# rest. A free takeoff can recover at most its own momentum.
					var reserve := clampf(velocity.dot(move_dir) * 0.55, 0.0, 1.15)
					if braced:
						reserve = maxf(reserve, 0.65)
					_lip_drive = move_dir * reserve
		LegMotion.Phase.FLIGHT:
			var dy := _legs.flight(delta, _gravity)
			stand_lift = _legs.lift
			_sync_leg_collider()
			var start_y := global_position.y
			velocity.y = dy / delta
			_drive_chassis()
			if is_on_ceiling():
				_legs.body_speed = minf(0.0, _legs.body_speed)
			if is_on_floor():
				var blocked := maxf(0.0, global_position.y - start_y - dy)
				_legs.touch_down(blocked)
				_apply_leg_impact(-_legs.body_speed)
				_lip_drive = Vector3.ZERO
			elif dy > 0.0 and _lip_drive != Vector3.ZERO and _wall_normals.is_empty():
				# A solver can clip the approach a tick before liftoff, leaving
				# no persistent normal. Sweep the lip before restoring lost drive.
				var forward := _lip_drive.normalized()
				var clipped := _lip_drive.length() - velocity.dot(forward)
				if clipped > 0.0 and not test_move(global_transform, forward * 0.075, null, 0.001):
					velocity += forward * clipped
					_lip_drive = Vector3.ZERO
		LegMotion.Phase.ABSORB:
			var stop := _legs.absorb(delta)
			if stop > 0.0:
				_play_leg_sound(LEG_STOP, 0.74 * stop, lerpf(1.10, 0.88, stop))
			if not is_on_floor():
				velocity.y -= _gravity * delta
			_drive_chassis()
	stand_lift = _legs.lift
	leg_lift = _legs.lift

func _drive_chassis() -> void:
	# A sentry yellow card cuts drive power, leaving gravity and the turret active.
	if penalty.chassis_s > 0.0:
		velocity.x = 0.0
		velocity.z = 0.0
		spin_top_enabled = false
	# Reject motor input into existing contacts before moving. Otherwise the
	# solver alternates between advancing and pushing the chassis back out.
	var snap := floor_snap_length
	var following_rise := false
	_clip_wall_velocity()
	if not _wall_normals.is_empty() and is_on_floor() and velocity.y == 0.0:
		# Track the PVC crossfall instead of snapping down a full ledge beside
		# the wall. Allow 0.05 mm/tick of rise at 100 Hz for slow diagonal
		# slides. Let the solver handle steeper climbs and changes of slope.
		var floor_n := get_floor_normal()
		velocity.y = minf(0.005, -velocity.dot(floor_n) / floor_n.y)
		following_rise = velocity.y > 0.0
		floor_snap_length = safe_margin * 2.0 if _legs.phase == LegMotion.Phase.PUSH else safe_margin
	move_and_slide()
	if following_rise:
		# Positive velocity disables automatic floor snap, even for tiny rises.
		apply_floor_snap()
		velocity.y = 0.0
	floor_snap_length = snap
	_enforce_above_walkable_floor()
	_resolve_robot_collisions()
	_update_wall_contacts()
	_clip_wall_velocity()
	if not is_nan(_jump_start_y):
		if is_on_floor() or velocity.y <= 0.0:
			_jump_start_y = NAN
			_reset_stand()
		else:
			var rise := global_position.y - _jump_start_y
			var push := clampf(rise / MESH_BUILDER.CadRig.LEG_TRAVEL, 0.0, 1.0)
			leg_lift = push * smoothstep(0.0, 2.0, velocity.y)

func _update_wall_contacts() -> void:
	if is_on_wall():
		# At rest, a corner may alternate between the two faces in the report.
		if get_position_delta().length_squared() > 1e-8:
			_wall_normals.clear()
		for i in get_slide_collision_count():
			_add_wall_contacts(get_slide_collision(i))
	elif not _wall_normals.is_empty():
		# Parallel travel sometimes reports only the floor. Recheck the box
		# at rest to distinguish that case from driving past the wall's end.
		if _leg_front_contact_persists():
			return
		_wall_normals.clear()
		if test_move(global_transform, Vector3.ZERO, _wall_probe, safe_margin + 0.002, true, 16):
			_add_wall_contacts(_wall_probe)

func _leg_front_contact_persists() -> bool:
	# An oblique sweep can stop one margin short of the resting gap. Confirm
	# only the original face here. Extra normals at mesh seams deflect a slide.
	if control_mode != "player" or not cad_rig.leg or not is_on_floor() or climbing_step() or _wall_normals.size() != 1:
		return false
	var wall := _wall_normals[0]
	if not _faces_step(wall, Vector3.ZERO, LEG_STEP_ALIGNMENT):
		return false
	var normal := Vector3(wall.x, 0, wall.y)
	# Sweep into the face. An overlap alone can miss the thin horizontal
	# strip between the tunnel ceiling and the top of the beam.
	if not test_move(global_transform, -normal * (safe_margin + 0.005), _wall_probe, safe_margin, true, 16):
		return false
	for i in _wall_probe.get_collision_count():
		if _wall_probe.get_normal(i).dot(normal) > 0.9999 and _wall_probe.get_collider(i) is StaticBody3D:
			return true
	return false

func _add_wall_contacts(hit: KinematicCollision3D) -> void:
	var floor_y := cos(floor_max_angle)
	for j in hit.get_collision_count():
		var n := hit.get_normal(j)
		if absf(n.y) >= floor_y:
			continue
		var wall := Vector2(n.x, n.z).normalized()
		if wall not in _wall_normals and hit.get_collider(j) is StaticBody3D:
			_wall_normals.append(wall)

func _clip_wall_velocity() -> void:
	if _wall_normals.is_empty():
		return
	var drive := Vector2(velocity.x, velocity.z)
	var slide := drive
	var most_inward := 0.0
	for wall in _wall_normals:
		var vn := drive.dot(wall)
		if vn < most_inward:
			most_inward = vn
			slide = drive - wall * vn
	# In a corner the closest tangent may point through the second face.
	# In that case the closest legal horizontal velocity is zero.
	for wall in _wall_normals:
		if slide.dot(wall) < -0.00001:
			slide = Vector2.ZERO
			break
	velocity.x = slide.x
	velocity.z = slide.y

func _enforce_above_walkable_floor() -> void:
	## Anti-floor-clipping guard for hollow ConcavePolygonShape3D raised decks (0.20m Trapezoid/Highway, 0.30m Highland):
	## If a robot ever slips through a thin ramp seam under a deck, pop it cleanly back onto the walkable top surface!
	var rm := GameConfig.godot_to_rm(global_position)
	var pvc_y := GameConfig.Field.ground(rm.y)
	if global_position.y < pvc_y - 0.03:
		global_position.y = pvc_y + 0.02
		velocity.y = maxf(0.0, velocity.y)
	# Never snap up onto tunnel roofs when inside or entering a low <260mm tunnel portal!
	if tunnel_fold_state != "normal" or GameConfig.Field.near_portal(Vector2(rm.x, rm.y), 0.50, 0.18):
		return
	var space := get_world_3d().direct_space_state
	if space == null:
		return
	var q_floor := PhysicsRayQueryParameters3D.create(
		global_position + Vector3(0.0, 0.44, 0.0),
		global_position + Vector3(0.0, 0.03, 0.0),
		1
	)
	q_floor.collide_with_areas = false
	var hit := space.intersect_ray(q_floor)
	if not hit.is_empty():
		var hit_y: float = float(hit["position"].y)
		var ny: float = float(hit["normal"].y)
		if ny >= 0.78 and hit_y > global_position.y + 0.045:
			global_position.y = hit_y + 0.015
			velocity.y = maxf(0.0, velocity.y)

func _resolve_robot_collisions() -> void:
	for i in range(get_slide_collision_count()):
		var col := get_slide_collision(i)
		if col == null:
			continue
		var collider := col.get_collider()
		var n: Vector3 = col.get_normal()
		if collider is CharacterBody3D and collider != self:
			var away := Vector3(global_position.x - collider.global_position.x, 0.0, global_position.z - collider.global_position.z)
			if away.length_squared() < 0.0004:
				away = Vector3(1.0, 0.0, 0.0)
			else:
				away = away.normalized()
			if n.y > 0.35:
				# Never ride on top of another robot: slide cleanly off!
				velocity.x = away.x * 1.35
				velocity.z = away.z * 1.35
				velocity.y = minf(velocity.y, -0.8)
				return
			else:
				# Realistic elastic bumper collision & smooth momentum conservation (zero gentle-contact pinball jitter!)
				var rel_n: float = (velocity - collider.velocity).dot(away)
				if rel_n < -0.18:
					var impulse := clampf(-rel_n * 0.55, 0.0, 2.2)
					velocity.x += away.x * (impulse * 0.5)
					velocity.z += away.z * (impulse * 0.5)
					if MatchRules.is_authority():
						collider.velocity.x -= away.x * (impulse * 0.5)
						collider.velocity.z -= away.z * (impulse * 0.5)

func _update_tunnel_fold(delta: float) -> void:
	## Both Guigui roles use the same 0.28 s fold and release transition.
	if not bool(spec["can_crawl_tunnel"]):
		tunnel_fold_state = "normal"
		tunnel_fold_alpha = 0.0
		return
	var rm := GameConfig.godot_to_rm(global_position)
	var center := Vector2(rm.x, rm.y)
	var motion := Vector2(velocity.x, -velocity.z)
	# Keep looking through the entrance while folding slows the chassis.
	# Otherwise that very slowdown reverses the transition every few ticks.
	var lookahead := minf(motion.length() * 0.21, 0.58)
	if tunnel_fold_state != "normal" and motion.length_squared() > 0.0025:
		lookahead = 0.58
	var ahead := center + motion.normalized() * lookahead
	var in_zone := rm.z <= 0.32 and (GameConfig.Field.near_portal(center, 0.34, 0.02)
		or GameConfig.Field.near_portal(ahead, 0.34, 0.02))
	# A 225 mm hull plus two 12 mm recovery margins leaves no room
	# for the slope of the PVC sheet in the two 250 mm portals.
	if in_zone and GameConfig.Field.near_portal(center, 0.42, 0.02):
		safe_margin = 0.002
	else:
		safe_margin = 0.012
	var fold_rate := 1.0 / 0.28
	match tunnel_fold_state:
		"normal":
			tunnel_fold_alpha = 0.0
			if in_zone:
				tunnel_fold_state = "folding"
		"folding":
			tunnel_fold_alpha = minf(1.0, tunnel_fold_alpha + delta * fold_rate)
			if not in_zone and tunnel_fold_alpha < 0.45:
				tunnel_fold_state = "unfolding"
			elif tunnel_fold_alpha >= 1.0:
				tunnel_fold_state = "crawling"
		"crawling":
			tunnel_fold_alpha = 1.0
			if not in_zone:
				tunnel_fold_state = "unfolding"
		"unfolding":
			if in_zone:
				tunnel_fold_state = "folding"
			else:
				tunnel_fold_alpha = maxf(0.0, tunnel_fold_alpha - delta * fold_rate)
				if tunnel_fold_alpha <= 0.0:
					tunnel_fold_state = "normal"

func _step_player_builtin_autoaim(delta: float) -> bool:
	# In perspective, distance from the screen centre increases monotonically
	# with the angle to the camera axis. Compare the same cosine for every
	# target, before lead or drop. Cover and protection only affect impacts.
	var view: Node3D = aim_cam_anchor
	if cam_tpv.current:
		view = cam_tpv
	elif cam_fpv.current and is_processing():
		view = cam_fpv
	var cam_origin := view.global_position
	var aim_fwd := -view.global_basis.z.normalized()
	var muzzle_pos := muzzle_node.global_position
	var best_pt := Vector3.ZERO
	var best_score := cos(deg_to_rad(38.0))
	var best_id := ""
	var best_fire_window := true
	var bullet_spd := maxf(10.0, float(spec["bullet_speed"]))
	_player_builtin_aim_locked = false
	_player_rune_aim_active = false

	# Selecting Q never redirects the sight to a vehicle between lit blades.
	if rune_mode:
		var rt := _track_rune(delta)
		if rt.valid:
			_player_builtin_aim_locked = true
			_player_rune_aim_active = true
			_player_locked_target_id = "rune_blade:%d" % rt.blade_idx
			_player_aim_fire_window_ok = rt.on_target
			return rt.on_target
		_player_locked_target_id = ""
		_player_builtin_aim_locked = false
		_player_aim_fire_window_ok = false
		gimbal_yaw_rate = 0.0
		gimbal_pitch_rate = 0.0
		return false

	for other in MatchRules.get_all_robots():
		if not is_instance_valid(other) or not other.is_alive or other.team == team:
			continue
		var center: Vector3 = other.global_position
		var spinning: bool = other.spin_top_enabled
		var height := 0.0
		var count := 0
		var facing := -1.0
		var plate_score := -1.0
		var point := Vector3.ZERO
		for plate in other.armor_plates:
			if not is_instance_valid(plate):
				continue
			var pt: Vector3 = plate.global_position
			height += pt.y
			count += 1
			var outward := Vector2(pt.x - center.x, pt.z - center.z).normalized()
			var to_me := Vector2(cam_origin.x - pt.x, cam_origin.z - pt.z).normalized()
			var face := outward.dot(to_me)
			facing = maxf(facing, face)
			if face > 0.22:
				var score := aim_fwd.dot(cam_origin.direction_to(pt))
				if score > plate_score:
					plate_score = score
					point = pt
		if facing <= 0.22:
			continue
		# Keep tracking the centre of a spinning armor ring between plates.
		if spinning:
			point = Vector3(center.x, height / count, center.z)
			plate_score = aim_fwd.dot(cam_origin.direction_to(point))
		var dist := muzzle_pos.distance_to(point)
		if plate_score <= best_score or dist > 15.0:
			continue
		best_score = plate_score
		best_id = other.robot_id
		var tof := minf(Ballistics.flight_time(dist, bullet_spd), 0.70)
		var relative: Vector3 = other.velocity - velocity * 0.75
		relative.y = 0.0
		best_pt = point + relative * tof
		best_fire_window = not spinning or facing >= 0.68

	var opp := "blue" if team == "red" else "red"
	var drift := Vector3(velocity.x, 0.0, velocity.z) * 0.75
	for post_site in [opp, team]:
		var site: Dictionary = MatchRules.team_state[post_site]
		if site.outpost_hp <= 0.0 or site.get("outpost_owner", post_site) == team:
			continue
		var post: Dictionary = MatchRules.outposts.get(post_site, {})
		var rotor: Node3D = post.get("rotor")
		if not is_instance_valid(rotor):
			continue
		var center := rotor.global_position
		var dist := muzzle_pos.distance_to(center)
		if dist > 15.0:
			continue
		var score := -1.0
		for plate in post.plates:
			if not is_instance_valid(plate):
				continue
			var dir := cam_origin.direction_to(plate.global_position)
			if plate.global_basis.z.dot(-dir) > 0.20:
				score = maxf(score, aim_fwd.dot(dir))
		if score <= best_score:
			continue
		best_score = score
		best_id = "outpost:" + post_site
		var to_me := Vector3(cam_origin.x - center.x, 0.0, cam_origin.z - center.z).normalized()
		var tof := minf(Ballistics.flight_time(dist, bullet_spd), 0.70)
		var lead := MatchRules.rotor_speed(post_site) * tof
		var future_face := -1.0
		for plate in post.plates:
			if is_instance_valid(plate):
				var normal: Vector3 = plate.global_basis.z.rotated(Vector3.UP, lead)
				var face := normal.dot(to_me)
				if face > future_face:
					future_face = face
					center.y = plate.global_position.y
		best_pt = center + to_me * 0.2765 - drift * tof
		best_fire_window = future_face >= 0.82

	if MatchRules.team_state[opp].base_hp > 0.0 and MatchRules.bases.has(opp):
		for plate in MatchRules.bases[opp].plates:
			if not is_instance_valid(plate):
				continue
			var point: Vector3 = plate.global_position
			var dir := cam_origin.direction_to(point)
			var score := aim_fwd.dot(dir)
			var dist := muzzle_pos.distance_to(point)
			if score <= best_score or dist > 15.0 or plate.global_basis.z.dot(-dir) < 0.18:
				continue
			best_score = score
			best_id = "base:" + opp
			best_pt = point - drift * minf(Ballistics.flight_time(dist, bullet_spd), 0.70)
			best_fire_window = true

	if best_id.is_empty():
		_player_locked_target_id = ""
		_player_aim_fire_window_ok = true
		gimbal_yaw_rate = lerpf(gimbal_yaw_rate, 0.0, minf(1.0, delta * 14.0))
		gimbal_pitch_rate = lerpf(gimbal_pitch_rate, 0.0, minf(1.0, delta * 14.0))
		return false

	_player_builtin_aim_locked = true
	_player_locked_target_id = best_id
	var dv_f: Vector3 = best_pt - muzzle_pos
	var horiz: float = Vector2(dv_f.x, dv_f.z).length()
	var target_yaw: float = atan2(-dv_f.x, -dv_f.z)
	var target_pitch := clampf(Ballistics.aim_pitch(horiz, dv_f.y, bullet_spd), deg_to_rad(-28.0), deg_to_rad(44.0))
	# Critically-damped silky gimbal tracking (zeta=1.0 -> zero overshoot or snap-jitter in FPV!)
	_drive_gimbal_smooth(target_yaw, target_pitch, delta, 20.0, 1.0, 10.5, 8.5)
	var yaw_err := absf(angle_difference(gimbal_yaw, target_yaw))
	var pitch_err := absf(gimbal_pitch - target_pitch)
	_player_aim_fire_window_ok = best_fire_window and (yaw_err < deg_to_rad(4.5)) and (pitch_err < deg_to_rad(4.5))
	return _player_aim_fire_window_ok

func _is_strafe_step_safe(dir_xz: Vector3) -> bool:
	## Verify 0.55m ahead has no cliff drop and no wall or guardrail,
	## while allowing smooth 12–23 deg ramps (where 0.55m horizontal spans up to 0.24m vertical)!
	var space := get_world_3d().direct_space_state
	if space == null or dir_xz.length_squared() < 0.01:
		return false
	var ahead := global_position + dir_xz.normalized() * 0.55
	var q_wall := PhysicsRayQueryParameters3D.create(
		global_position + Vector3(0.0, 0.16, 0.0),
		ahead + Vector3(0.0, 0.16, 0.0),
		collision_mask & (~2)
	)
	q_wall.collide_with_areas = false
	if not space.intersect_ray(q_wall).is_empty():
		return false
	var q_floor := PhysicsRayQueryParameters3D.create(
		ahead + Vector3(0.0, 0.30, 0.0),
		ahead + Vector3(0.0, -0.40, 0.0),
		1
	)
	q_floor.collide_with_areas = false
	var hit := space.intersect_ray(q_floor)
	if hit.is_empty():
		return false
	var dy := float(hit.position.y) - global_position.y
	if float(hit.normal.y) < 0.985:
		return absf(dy) <= 0.26 # Smooth ramp slope
	return dy >= -0.13 and dy <= 0.16

func _get_locked_or_primary_enemy() -> Node3D:
	if _ai_locked_enemy_id != "":
		for r in _ai_visible_enemies:
			if is_instance_valid(r) and r.robot_id == _ai_locked_enemy_id and r.is_alive:
				return r
	if not _ai_visible_enemies.is_empty() and is_instance_valid(_ai_visible_enemies[0]):
		return _ai_visible_enemies[0]
	return null

func get_aim_target_priority() -> int:
	# 0 = auto, 1 = robot (combat), 2 = outpost (siege)
	if control_mode == "rl_ai":
		if rl_fire_intent == "siege":
			return 2
		if rl_fire_intent == "combat":
			return 1
	return 0

func _drive_gimbal_smooth(target_yaw: float, target_pitch: float, delta: float, wn: float = 18.0, zeta: float = 1.0, max_yaw_rate: float = 9.0, max_pitch_rate: float = 7.0) -> void:
	## Unified critically-damped 2nd-order gimbal drive (zeta=1.0 -> zero overshoot, zero lock-drop jerk!).
	var dyaw := angle_difference(gimbal_yaw, target_yaw)
	var dpitch := clampf(target_pitch, deg_to_rad(-28.0), deg_to_rad(44.0)) - gimbal_pitch
	var yaw_acc := (wn * wn) * dyaw - (2.0 * zeta * wn) * gimbal_yaw_rate
	var pitch_acc := (wn * wn) * dpitch - (2.0 * zeta * wn) * gimbal_pitch_rate
	gimbal_yaw_rate = clampf(gimbal_yaw_rate + yaw_acc * delta, -max_yaw_rate, max_yaw_rate)
	gimbal_pitch_rate = clampf(gimbal_pitch_rate + pitch_acc * delta, -max_pitch_rate, max_pitch_rate)
	gimbal_yaw = wrapf(gimbal_yaw + gimbal_yaw_rate * delta, -PI, PI)
	gimbal_pitch = clampf(gimbal_pitch + gimbal_pitch_rate * delta, deg_to_rad(-28.0), deg_to_rad(44.0))
	_sync_gimbal_rotation()

func _get_ai_fire_control(target_kind: String, target_robot: Node3D) -> Dictionary:
	## Pure 20 Hz mechanical burst governed ONLY by official heat pool & slow Burst-Priority cooling!
	## NO artificial spinning rate throttling: spin vs static difference comes purely from real armor-plate geometry & optical tracking spread!
	if target_kind == "robot" and is_instance_valid(target_robot):
		var target_spinning := bool(target_robot.spin_top_enabled)
		var target_spin_down := float(target_robot.leg_spin_down_timer) > 0.0
		var target_spd := Vector2(target_robot.velocity.x, target_robot.velocity.z).length()
		if not target_spinning and (target_spin_down or target_spd < 0.55):
			return {"gate_interval": 0.0, "spread": 0.004, "case_id": 1}
		elif not target_spinning:
			return {"gate_interval": 0.0, "spread": 0.012, "case_id": 2}
		else:
			var hr_scale := clampf(rl_hit_rate / 0.42, 0.70, 1.35)
			return {
				"gate_interval": 0.0,
				"spread": 0.028 / sqrt(hr_scale),
				"case_id": 3,
			}
	elif target_kind == "outpost":
		return {"gate_interval": 0.0, "spread": 0.006, "case_id": 4}
	elif target_kind == "base":
		return {"gate_interval": 0.0, "spread": 0.010, "case_id": 5}
	return {"gate_interval": 0.0, "spread": 0.010, "case_id": 0}

func _has_front_plate_in_window(target_robot: Node3D, min_facing_dot: float = 0.76) -> bool:
	if not is_instance_valid(target_robot) or not target_robot.is_alive:
		return false
	var cam_pos := aim_cam_anchor.global_position if is_instance_valid(aim_cam_anchor) else muzzle_node.global_position
	for p in target_robot.armor_plates:
		if not is_instance_valid(p):
			continue
		var pp: Vector3 = p.global_position
		var pn: Vector3 = p.global_transform.basis.z.normalized()
		if pn.dot((cam_pos - pp).normalized()) >= min_facing_dot:
			return true
	return false

func _track_rune(delta: float) -> Dictionary:
	var speed := float(spec.bullet_speed)
	var origin := muzzle_node.global_position
	var target := MatchRules.get_active_rune_target(team, origin, speed)
	if not target.valid:
		return target
	var rotor := MatchRules.rune_rotor
	var axis := rotor.global_basis.z.normalized()
	var radius: Vector3 = target.pos - rotor.global_position
	var offset: Vector3 = target.pos - origin
	var flight := offset.length() / speed
	# Refine flight time using the projectile's quadratic drag and chassis velocity.
	# During flight the plate moves on an arc, with the shared shaft's actual phase.
	for i in 3:
		var distance := offset.length()
		flight = Ballistics.flight_time(distance, speed)
		var drop := Ballistics.drop(distance, speed)
		offset = rotor.global_position + radius.rotated(axis, MatchRules.rune.travel(flight)) - origin
		offset += Vector3.UP * drop - velocity * (distance / speed)
	# Lead the damped gimbal by its response time. Gate shots against the actual
	# intercept, never against the extra lead used to turn the motors.
	const WN := 20.0
	var lead := MatchRules.rune.travel(flight + 2.0 / WN - delta)
	var tracking := offset + radius.rotated(axis, lead) - radius.rotated(axis, MatchRules.rune.travel(flight))
	var yaw := atan2(-tracking.x, -tracking.z)
	var pitch := atan2(tracking.y, Vector2(tracking.x, tracking.z).length())
	_drive_gimbal_smooth(yaw, pitch, delta, WN, 1.0, 10.5, 8.5)
	var limit := 0.085 - 0.025 * float(MatchRules.rune_state[team].large_wins)
	var error := -gimbal_pitch_node.global_basis.z * offset.length() - offset
	target.on_target = error.length() < limit
	target.flight = flight
	return target

func _consider_ai_rune() -> void:
	# AI-only teams can request the rune opportunistically. Never redirect navigation
	# or spend the human operator's chances.
	if not MatchRules.can_open_rune(self) or weakened or ammo < 20 or hp < max_hp * 0.55:
		return
	var rotor := MatchRules.rune_rotor
	if not is_instance_valid(rotor) or _ai_closest_enemy_dist <= 3.5:
		return
	for ally in MatchRules.get_all_robots():
		if is_instance_valid(ally) and ally.team == team and ally.control_mode != "rl_ai":
			return
	var normal := rotor.global_basis.z * (1.0 if team == "blue" else -1.0)
	var toward_robot := (muzzle_node.global_position - rotor.global_position).normalized()
	if normal.dot(toward_robot) * float(spec.bullet_speed) > MatchRules.Rune.MIN_NORMAL_SPEED and _has_los(rotor.global_position + normal * 0.33):
		MatchRules.operator_action(self, "rune")

func _step_ai_rune(delta: float) -> bool:
	if not MatchRules.operator_rune_open(team) or MatchRules.rune_state[team].initiator != robot_id:
		return false
	if ammo < 1 or _ai_closest_enemy_dist <= 3.5:
		return false
	var target := _track_rune(delta)
	if not target.valid:
		return MatchRules.rune_state[team].next_group > 0.0
	if target.on_target and rl_ai_fire_accum >= maxf(0.30, target.flight + 0.1) and heat + 10.0 <= heat_limit and try_fire(0.004):
		rl_ai_fire_accum = 0.0
	return true

func _step_ai_isomorphic_autoaim(delta: float) -> void:
	rl_ai_fire_accum = minf(1.0, rl_ai_fire_accum + delta)
	if _ai_lock_hold_timer > 0.0:
		_ai_lock_hold_timer = maxf(0.0, _ai_lock_hold_timer - delta)
	if _ai_target_kind_hold_timer > 0.0:
		_ai_target_kind_hold_timer = maxf(0.0, _ai_target_kind_hold_timer - delta)

	# 1. Refresh physical LOS visibility for BOTH enemy robots and enemy Outpost/Base at 25 Hz (every 40ms)
	_ai_scan_accum += delta
	if _ai_scan_accum >= 0.04:
		_ai_scan_accum = 0.0
		_ai_visible_enemies.clear()
		_ai_closest_enemy_dist = 1e9
		for r in MatchRules.get_all_robots():
			if not is_instance_valid(r) or r.team == team or not r.is_alive or r.invuln_timer > 0.0:
				continue
			var d: float = global_position.distance_to(r.global_position)
			# Official realistic 17mm auto-aim combat envelope: 0..5.0m (0.25m exit hysteresis for currently locked enemy!)
			var max_r: float = 5.25 if (r.robot_id == _ai_locked_enemy_id) else 5.0
			if d <= max_r and _has_los(r.global_position + Vector3(0.0, 0.16, 0.0)):
				_ai_visible_enemies.append(r)
				if d < _ai_closest_enemy_dist:
					_ai_closest_enemy_dist = d
		# Focus-fire & anti-tank-bait sorting: prioritize low-HP & unshielded targets; never dump ammo into 99%-shielded enh_defense Sentry!
		if _ai_visible_enemies.size() > 1:
			_ai_visible_enemies.sort_custom(func(a: Node3D, b: Node3D) -> bool:
				var pa: float = 12.0 if (a.archetype == "tunnel_sentry" and a.stance == "enh_defense") else (2.2 if (a.archetype == "tunnel_sentry" and a.stance == "defense" and a.spin_top_enabled) else 0.0)
				var pb: float = 12.0 if (b.archetype == "tunnel_sentry" and b.stance == "enh_defense") else (2.2 if (b.archetype == "tunnel_sentry" and b.stance == "defense" and b.spin_top_enabled) else 0.0)
				var sa: float = global_position.distance_to(a.global_position) + (a.hp / maxf(1.0, a.max_hp)) * 3.5 + pa
				var sb: float = global_position.distance_to(b.global_position) + (b.hp / maxf(1.0, b.max_hp)) * 3.5 + pb
				return sa < sb
			)

		# Single-target lock hysteresis: NEVER hop between two nearby enemies at 25 Hz!
		var cur_locked: Node3D = null
		for r in _ai_visible_enemies:
			if r.robot_id == _ai_locked_enemy_id:
				cur_locked = r
				break
		if cur_locked == null:
			if not _ai_visible_enemies.is_empty():
				_ai_locked_enemy_id = _ai_visible_enemies[0].robot_id
				_ai_lock_hold_timer = 0.65
			else:
				_ai_locked_enemy_id = ""
		elif not _ai_visible_enemies.is_empty() and _ai_visible_enemies[0] != cur_locked and _ai_lock_hold_timer <= 0.0:
			var best_e: Node3D = _ai_visible_enemies[0]
			var s_cur: float = global_position.distance_to(cur_locked.global_position) + (cur_locked.hp / maxf(1.0, cur_locked.max_hp)) * 3.5
			var s_new: float = global_position.distance_to(best_e.global_position) + (best_e.hp / maxf(1.0, best_e.max_hp)) * 3.5
			if s_new + 1.5 < s_cur:
				_ai_locked_enemy_id = best_e.robot_id
				_ai_lock_hold_timer = 0.65

		var enemy_team := "blue" if team == "red" else "red"
		_ai_has_outpost_los = false
		_ai_outpost_site = ""
		var best_op_dist := 5.0
		# Check BOTH Outpost sites within realistic 5.0m auto-aim combat range
		for site_t in ["red", "blue"]:
			var sts: Dictionary = MatchRules.team_state.get(site_t, {})
			if float(sts.get("outpost_hp", 0.0)) > 0.0 and str(sts.get("outpost_owner", site_t)) != team:
				if not MatchRules.outposts.has(site_t) or not is_instance_valid(MatchRules.outposts[site_t].get("rotor")):
					continue
				var op: Vector3 = MatchRules.outposts[site_t]["rotor"].global_position
				var d_op_horiz := Vector2(global_position.x - op.x, global_position.z - op.z).length()
				var d_op := global_position.distance_to(op)
				# Hugging the rotating armor pillar (<1.8m) exceeds gimbal pitch limit!
				if d_op_horiz >= 1.8 and d_op <= best_op_dist:
					var op_front := op + (muzzle_node.global_position - op).normalized() * 0.34
					if _has_los(op_front):
						best_op_dist = d_op
						_ai_outpost_pt = op
						_ai_outpost_site = site_t
						_ai_has_outpost_los = true

		_ai_has_base_los = false
		if rl_fire_intent == "siege":
			var target := _visible_base_plate(enemy_team, muzzle_node.global_position)
			if target != null and global_position.distance_to(target.global_position) <= 5.2:
				_ai_has_base_los = true

		_consider_ai_rune()
	if _step_ai_rune(delta):
		return

	# 2. Role-aware RMUC 2027 Outpost/Robot/Base arbitration:
	# - Sentry (free ammo + Attack 3x cooling) is the PRIMARY Outpost breaker!
	# - Infantry (gold-bought ammo + slow 5/s cooling) only shoots Outpost as a last resort
	#   (finishing <=250 HP Outpost, OR friendly Sentry is dead/weakened/far >9m AND siege AND ammo>=40).
	var outpost_hp_now: float = float(MatchRules.team_state.get(_ai_outpost_site, {}).get("outpost_hp", 1000.0)) if _ai_outpost_site != "" else 1000.0
	var outpost_low_finish := _ai_has_outpost_los and _ai_outpost_site != "" and outpost_hp_now <= 250.0
	var allow_outpost_fire := false
	if _ai_has_outpost_los:
		if archetype == "tunnel_sentry":
			allow_outpost_fire = true
		elif outpost_low_finish:
			allow_outpost_fire = true
		elif rl_fire_intent == "siege" and ammo >= 40 and _ai_visible_enemies.is_empty():
			# Check if own Sentry is absent/dead/far from enemy Outpost before Infantry spends gold ammo on Outpost
			var own_sen_id := "red_sentry" if team == "red" else "blue_sentry"
			var own_sen: Node = MatchRules.robots.get(own_sen_id, null)
			var sen_available: bool = is_instance_valid(own_sen) and bool(own_sen.is_alive) and (not bool(own_sen.weakened)) and own_sen.global_position.distance_to(_ai_outpost_pt) <= 9.0
			if not sen_available:
				allow_outpost_fire = true

	var primary_e_check: Node3D = _ai_visible_enemies[0] if not _ai_visible_enemies.is_empty() else null
	var primary_is_tank_bait: bool = (
		is_instance_valid(primary_e_check)
		and primary_e_check.archetype == "tunnel_sentry"
		and (primary_e_check.stance == "enh_defense" or (primary_e_check.stance == "defense" and bool(primary_e_check.spin_top_enabled)))
		and _ai_closest_enemy_dist >= 2.2
		and hp >= max_hp * 0.50
	)
	if _ai_visible_enemies.is_empty() or outpost_low_finish or (archetype == "tunnel_sentry" and allow_outpost_fire and primary_is_tank_bait):
		_ai_close_defense_latch = false
	elif _ai_closest_enemy_dist <= (4.8 if archetype == "tunnel_sentry" else 5.8):
		_ai_close_defense_latch = true
	elif _ai_closest_enemy_dist > 6.3:
		_ai_close_defense_latch = false

	var want_kind := "none"
	if rl_fire_intent == "siege":
		if _ai_close_defense_latch:
			want_kind = "robot"
		elif allow_outpost_fire:
			want_kind = "outpost"
		elif _ai_has_base_los:
			want_kind = "base"
		elif not _ai_visible_enemies.is_empty():
			want_kind = "robot"
	else:
		var only_enh_def_bait: bool = (
			is_instance_valid(primary_e_check)
			and primary_e_check.archetype == "tunnel_sentry"
			and primary_e_check.stance == "enh_defense"
			and _ai_closest_enemy_dist >= 2.2
		)
		var primary_e_low_hp: bool = is_instance_valid(primary_e_check) and (float(primary_e_check.hp) / maxf(1.0, float(primary_e_check.max_hp)) < 0.45)
		var primary_close_threat: bool = is_instance_valid(primary_e_check) and ((_ai_closest_enemy_dist <= 4.5 and not primary_is_tank_bait) or primary_e_low_hp)
		var sentry_outpost_focus: bool = (
			archetype == "tunnel_sentry"
			and allow_outpost_fire
			and global_position.distance_to(_ai_outpost_pt) <= 5.0
			and hp >= max_hp * 0.50
			and not primary_close_threat
		)
		if archetype == "tunnel_sentry" and allow_outpost_fire and (sentry_outpost_focus or ((not _ai_close_defense_latch) and (_ai_visible_enemies.is_empty() or only_enh_def_bait))):
			want_kind = "outpost"
		elif not _ai_visible_enemies.is_empty():
			want_kind = "robot"
		elif allow_outpost_fire:
			want_kind = "outpost"
		elif _ai_has_base_los:
			want_kind = "base"

	var cur_kind_valid := (
		(_ai_active_target_kind == "robot" and not _ai_visible_enemies.is_empty())
		or (_ai_active_target_kind == "outpost" and _ai_has_outpost_los)
		or (_ai_active_target_kind == "base" and _ai_has_base_los)
	)
	if want_kind != _ai_active_target_kind:
		if not cur_kind_valid or _ai_target_kind_hold_timer <= 0.0 or want_kind == "none":
			_ai_active_target_kind = want_kind
			_ai_target_kind_hold_timer = 0.60 if want_kind != "none" else 0.0

	var locked_enemy: Node3D = _get_locked_or_primary_enemy()
	var aim_sig := "none"
	if _ai_active_target_kind == "robot" and is_instance_valid(locked_enemy):
		aim_sig = "robot:" + locked_enemy.robot_id
	elif _ai_active_target_kind == "outpost" and _ai_has_outpost_los:
		aim_sig = "outpost:" + _ai_outpost_site
	elif _ai_active_target_kind == "base" and _ai_has_base_los:
		aim_sig = "base"

	if aim_sig != _ai_last_aim_slot_sig:
		_ai_last_aim_slot_sig = aim_sig
		_ai_smooth_cmd_inited = false
		if native_accel != null:
			native_accel.reset_ai_slot(ai_aim_slot_id)

	# Compute true 3D geometric reference point + gravity drop for sanity-cone clamping & smooth fallback slew!
	var ref_pt := Vector3.ZERO
	var has_ref := false
	var base_siege_fire := false
	var outpost_plate_ready := true
	if _ai_active_target_kind == "robot" and is_instance_valid(locked_enemy) and locked_enemy.is_alive:
		ref_pt = locked_enemy.global_position + Vector3(0.0, 0.16, 0.0)
		if native_accel == null:
			# Aim directly at the most front-facing enemy ARMOR PLATE (not body center!) + 1st-order lead
			var best_pd := -1.0
			var r_ctr: Vector3 = locked_enemy.global_position
			var cam_o: Vector3 = aim_cam_anchor.global_position if is_instance_valid(aim_cam_anchor) else muzzle_node.global_position
			for pl in locked_enemy.armor_plates:
				if not is_instance_valid(pl):
					continue
				var pp: Vector3 = pl.global_position
				var out_v := Vector3(pp.x - r_ctr.x, 0.0, pp.z - r_ctr.z)
				var to_s := Vector3(cam_o.x - pp.x, 0.0, cam_o.z - pp.z)
				if out_v.length_squared() > 1e-4 and to_s.length_squared() > 1e-4:
					var d_f: float = out_v.normalized().dot(to_s.normalized())
					if d_f > best_pd:
						best_pd = d_f
						ref_pt = pp
			var dist_est: float = (ref_pt - muzzle_node.global_position).length()
			var tof := minf(Ballistics.flight_time(dist_est, float(spec.bullet_speed)), 0.65)
			var enemy_v: Vector3 = locked_enemy.velocity
			var rel_v: Vector3 = enemy_v - velocity * 0.65
			rel_v.y = 0.0
			ref_pt += rel_v * tof
		has_ref = true
	elif _ai_active_target_kind == "outpost" and _ai_has_outpost_los:
		ref_pt = _ai_outpost_pt
		if native_accel == null and _ai_outpost_site != "" and MatchRules.outposts.has(_ai_outpost_site):
			# Aim smoothly at Outpost front rotor meridian (r=0.2765m) and predict rotating plate arrival over bullet TOF!
			var o_info: Dictionary = MatchRules.outposts[_ai_outpost_site]
			var o_plates: Array = o_info.get("plates", [])
			var cam_op: Vector3 = aim_cam_anchor.global_position if is_instance_valid(aim_cam_anchor) else muzzle_node.global_position
			var to_me_op := Vector3(cam_op.x - _ai_outpost_pt.x, 0.0, cam_op.z - _ai_outpost_pt.z)
			var to_me_op_n := to_me_op.normalized() if to_me_op.length_squared() > 1e-4 else Vector3.BACK
			var dist_op := (cam_op - _ai_outpost_pt).length()
			var tof_op := minf(Ballistics.flight_time(dist_op, float(spec.bullet_speed)), 0.65)
			if to_me_op.length_squared() > 1e-4:
				ref_pt = _ai_outpost_pt + to_me_op_n * 0.2765 - Vector3(velocity.x, 0.0, velocity.z) * (0.65 * tof_op)
			var lead_ang := MatchRules.rotor_speed(_ai_outpost_site) * tof_op
			var best_op_fut_dot := -1.0
			for opl in o_plates:
				if not is_instance_valid(opl):
					continue
				var pn_fut: Vector3 = opl.global_transform.basis.z.normalized().rotated(Vector3.UP, lead_ang)
				var fd_op: float = pn_fut.dot(to_me_op_n)
				if fd_op > best_op_fut_dot:
					best_op_fut_dot = fd_op
					ref_pt.y = opl.global_position.y
			outpost_plate_ready = (best_op_fut_dot >= 0.82)
		has_ref = true
	elif _ai_active_target_kind == "base" and _ai_has_base_los:
		# Recheck between AI decisions: a temporary exposure can expire mid-burst.
		var opp_bt := "blue" if team == "red" else "red"
		var plate := _visible_base_plate(opp_bt, muzzle_node.global_position)
		if plate != null:
			ref_pt = plate.global_position
			has_ref = true
			base_siege_fire = true
		else:
			_ai_has_base_los = false

	var ref_yaw := gimbal_yaw
	var ref_pitch := gimbal_pitch
	if has_ref:
		var dv := ref_pt - muzzle_node.global_position
		var horiz := Vector2(dv.x, dv.z).length()
		ref_yaw = atan2(-dv.x, -dv.z)
		ref_pitch = clampf(Ballistics.aim_pitch(horiz, dv.y, float(spec.bullet_speed)), deg_to_rad(-28.0), deg_to_rad(44.0))

	# 3. Pack live 250 Hz world positions & outward normals of ONLY the SINGLE locked target for C++ IPPE + V-APF/OutpostEKF + MPC!
	if native_accel != null and (_ai_active_target_kind == "robot" or _ai_active_target_kind == "outpost") and has_ref:
		var plates_flat := PackedFloat64Array()
		var cam_pos := aim_cam_anchor.global_position if is_instance_valid(aim_cam_anchor) else muzzle_node.global_position
		var is_outpost_target := (_ai_active_target_kind == "outpost")
		if not is_outpost_target:
			# CRITICAL: ONLY feed the single locked enemy's armor plates (NEVER mix two nearby robots into 1 V-APF tracker!)
			if is_instance_valid(locked_enemy) and locked_enemy.is_alive:
				for p in locked_enemy.armor_plates:
					if not is_instance_valid(p):
						continue
					var pp: Vector3 = p.global_position
					var pn: Vector3 = p.global_transform.basis.z.normalized()
					if pn.dot((cam_pos - pp).normalized()) > 0.18:
						plates_flat.append(pp.x)
						plates_flat.append(pp.y)
						plates_flat.append(pp.z)
						plates_flat.append(pn.x)
						plates_flat.append(pn.y)
						plates_flat.append(pn.z)
		else:
			var target_site := _ai_outpost_site if _ai_outpost_site != "" else ("blue" if team == "red" else "red")
			if float(MatchRules.team_state[target_site]["outpost_hp"]) > 0.0 and str(MatchRules.team_state[target_site].get("outpost_owner", target_site)) != team and MatchRules.outposts.has(target_site):
				var o_plates: Array = MatchRules.outposts[target_site].get("plates", [])
				for p in o_plates:
					if not is_instance_valid(p):
						continue
					var pp: Vector3 = p.global_position
					var pn: Vector3 = p.global_transform.basis.z.normalized()
					if pn.dot((cam_pos - pp).normalized()) > 0.18:
						plates_flat.append(pp.x)
						plates_flat.append(pp.y)
						plates_flat.append(pp.z)
						plates_flat.append(pn.x)
						plates_flat.append(pn.y)
						plates_flat.append(pn.z)

		var state11 := PackedFloat64Array([
			MatchRules.elapsed_s,
			gimbal_yaw,
			gimbal_pitch,
			cam_pos.x,
			cam_pos.y,
			cam_pos.z,
			velocity.x,
			velocity.y,
			velocity.z,
			float(spec["bullet_speed"]),
			1.0 if is_outpost_target else 0.0,
		])
		var res: PackedFloat64Array = native_accel.step_ai_aim(ai_aim_slot_id, state11, plates_flat)
		if res.size() >= 5 and res[0] > 0.5:
			ai_aim_locked = true
			ai_aim_p_hit = float(res[4])
			var raw_yaw := float(res[1])
			var raw_pitch := float(res[2])
			var want_fire := (res[3] > 0.5)

			# Physical sanity cone around true 3D target center: rejects any transient EKF/IPPE spin-handoff spike!
			var yaw_err_from_ref := angle_difference(ref_yaw, raw_yaw)
			var clamped_yaw := wrapf(ref_yaw + clampf(yaw_err_from_ref, deg_to_rad(-15.0), deg_to_rad(15.0)), -PI, PI)
			var clamped_pitch := clampf(ref_pitch + clampf(raw_pitch - ref_pitch, deg_to_rad(-11.0), deg_to_rad(11.0)), deg_to_rad(-28.0), deg_to_rad(44.0))

			# Mild 1st-order command low-pass filter suppresses high-freq spinning-plate sawtooth jitter without hurting tracking!
			if not _ai_smooth_cmd_inited:
				_ai_smooth_cmd_yaw = clamped_yaw
				_ai_smooth_cmd_pitch = clamped_pitch
				_ai_smooth_cmd_inited = true
			else:
				var lpf := minf(1.0, delta * 24.0)
				_ai_smooth_cmd_yaw = lerp_angle(_ai_smooth_cmd_yaw, clamped_yaw, lpf)
				_ai_smooth_cmd_pitch = lerpf(_ai_smooth_cmd_pitch, clamped_pitch, lpf)

			_drive_gimbal_smooth(_ai_smooth_cmd_yaw, _ai_smooth_cmd_pitch, delta, 18.0, 1.0, 9.0, 7.0)
			var fc := _get_ai_fire_control(_ai_active_target_kind, locked_enemy)
			var gate_iv := float(fc["gate_interval"])
			var fire_spread := float(fc["spread"])
			var case_id := int(fc["case_id"])
			var heat_cost := 0.0 if (archetype == "tunnel_sentry" and stance == "enh_attack") else 10.0
			var can_afford_heat := (heat + heat_cost <= heat_limit)
			var fire_window_ok := want_fire
			if case_id == 1 and not fire_window_ok:
				var yaw_to_cmd := absf(angle_difference(gimbal_yaw, _ai_smooth_cmd_yaw))
				var pitch_to_cmd := absf(gimbal_pitch - _ai_smooth_cmd_pitch)
				if yaw_to_cmd < 0.028 and pitch_to_cmd < 0.028:
					fire_window_ok = true
			if case_id == 3 and not fire_window_ok and is_instance_valid(locked_enemy):
				# If V-APF lead solver is still converging on fast spin, allow gated window shots when plate faces us
				var yaw_to_cmd3 := absf(angle_difference(gimbal_yaw, _ai_smooth_cmd_yaw))
				var pitch_to_cmd3 := absf(gimbal_pitch - _ai_smooth_cmd_pitch)
				if yaw_to_cmd3 < 0.045 and pitch_to_cmd3 < 0.045 and _has_front_plate_in_window(locked_enemy, 0.72):
					fire_window_ok = true
			if fire_window_ok and absf(yaw_err_from_ref) < deg_to_rad(14.0) and can_afford_heat and rl_ai_fire_accum >= gate_iv:
				if try_fire(fire_spread):
					rl_ai_fire_accum = 0.0
			return

	ai_aim_locked = false
	ai_aim_p_hit = 0.0

	# 4. Unified smooth slew using the EXACT same critically-damped 2nd-order gimbal motor (NEVER hard-zero velocity!)
	if has_ref:
		if not _ai_smooth_cmd_inited:
			_ai_smooth_cmd_yaw = ref_yaw
			_ai_smooth_cmd_pitch = ref_pitch
			_ai_smooth_cmd_inited = true
		else:
			var lpf_s := minf(1.0, delta * 16.0)
			_ai_smooth_cmd_yaw = lerp_angle(_ai_smooth_cmd_yaw, ref_yaw, lpf_s)
			_ai_smooth_cmd_pitch = lerpf(_ai_smooth_cmd_pitch, ref_pitch, lpf_s)
		_drive_gimbal_smooth(_ai_smooth_cmd_yaw, _ai_smooth_cmd_pitch, delta, 16.0, 1.0, 8.5, 6.5)
		var fc_fb := _get_ai_fire_control(_ai_active_target_kind, locked_enemy)
		var gate_fb := float(fc_fb["gate_interval"])
		var spread_fb := float(fc_fb["spread"])
		var case_fb := int(fc_fb["case_id"])
		var heat_cost_fb := 0.0 if (archetype == "tunnel_sentry" and stance == "enh_attack") else 10.0
		var can_afford_fb := (heat + heat_cost_fb <= heat_limit)
		if base_siege_fire:
			if absf(angle_difference(gimbal_yaw, ref_yaw)) < 0.10 and can_afford_fb and rl_ai_fire_accum >= gate_fb:
				if try_fire(spread_fb):
					rl_ai_fire_accum = 0.0
		elif native_accel == null and can_afford_fb and rl_ai_fire_accum >= gate_fb:
			var yaw_err_fb := absf(angle_difference(gimbal_yaw, ref_yaw))
			var pitch_err_fb := absf(gimbal_pitch - ref_pitch)
			if yaw_err_fb < 0.06 and pitch_err_fb < 0.06:
				var plate_ok_fb := true
				if case_fb == 3 and is_instance_valid(locked_enemy):
					plate_ok_fb = _has_front_plate_in_window(locked_enemy, 0.72)
				elif case_fb == 4:
					plate_ok_fb = outpost_plate_ready
				if plate_ok_fb and try_fire(spread_fb):
					rl_ai_fire_accum = 0.0
	else:
		# Smoothly damp residual gimbal rate when no target is visible
		gimbal_yaw_rate = lerpf(gimbal_yaw_rate, 0.0, minf(1.0, delta * 12.0))
		gimbal_pitch_rate = lerpf(gimbal_pitch_rate, 0.0, minf(1.0, delta * 12.0))

func _visible_base_plate(enemy: String, origin: Vector3) -> Area3D:
	if not MatchRules.is_base_vulnerable(enemy) or not MatchRules.bases.has(enemy):
		return null
	var best: Area3D = null
	var facing := 0.18
	for plate: Area3D in MatchRules.bases[enemy].plates:
		if not is_instance_valid(plate) or not plate.visible or plate.collision_layer != 4:
			continue
		var score := plate.global_basis.z.dot((origin - plate.global_position).normalized())
		if score <= facing:
			continue
		var ray := PhysicsRayQueryParameters3D.create(origin, plate.global_position, 1)
		ray.hit_from_inside = true
		if get_world_3d().direct_space_state.intersect_ray(ray).is_empty():
			best = plate
			facing = score
	return best

func _has_los(target_pos: Vector3) -> bool:
	var space := get_world_3d().direct_space_state
	if space == null:
		return false
	var q := PhysicsRayQueryParameters3D.create(muzzle_node.global_position, target_pos, 1)
	q.collide_with_areas = false
	q.collide_with_bodies = true
	return space.intersect_ray(q).is_empty()

func _step_remote(delta: float) -> void:
	# NetworkManager sets the host position directly. Restore the accepted
	# heading after physics has reset the interpolated visual transform.
	if MatchRules.is_authority():
		chassis_visual.rotation.y = net_target_chassis_yaw
		_check_tunnel_buff_crossing()
		return
	_interpolate_remote_pose(delta)

func _interpolate_remote_pose(delta: float) -> void:
	var weight := minf(1.0, delta * 18.0)
	global_position = global_position.lerp(net_target_pos, weight)
	# Blend the push with the body rise so a new packet cannot drive the
	# wheels below the launch plane. A folded snapshot clears all travel.
	stand_lift = lerpf(stand_lift, net_target_stand_lift, weight)
	if stand_lift < 0.001:
		stand_lift = 0.0
	leg_lift = lerpf(leg_lift, net_target_leg_lift, weight) if net_target_leg_lift > 0.0 else stand_lift
	chassis_visual.rotation.y = lerp_angle(chassis_visual.rotation.y, net_target_chassis_yaw, weight)
	gimbal_yaw = lerp_angle(gimbal_yaw, net_target_gimbal_yaw, minf(1.0, delta * 22.0))
	gimbal_pitch = lerpf(gimbal_pitch, net_target_gimbal_pitch, minf(1.0, delta * 22.0))

func apply_mouse_look(rel: Vector2, sensitivity: float = 0.0028) -> void:
	if auto_aim_active and ((ext_aim_valid and not rune_mode) or _player_builtin_aim_locked):
		return
	gimbal_yaw -= rel.x * sensitivity
	gimbal_pitch = clampf(gimbal_pitch - rel.y * sensitivity, MANUAL_MIN_PITCH, deg_to_rad(32.0))
	# Apply mouse input before the next draw, including frames between ticks.
	if is_alive:
		_sync_gimbal_rotation()
		cad_rig.pose_head(chassis_visual, gimbal_yaw_node, gimbal_pitch_node.rotation.x, tunnel_fold_alpha)

func try_switch_stance(new_stance: String) -> void:
	if archetype != "tunnel_sentry" or weakened or stance_cd > 0.0:
		return
	if not GameConfig.STANCES.has(new_stance) or new_stance == stance:
		return
	if new_stance.begins_with("enh_") and float(enh_budgets.get(new_stance, 0.0)) <= 0.1:
		return
	stance = new_stance
	if stance == "enh_attack":
		heat = 0.0
		overheat_active = false
	stance_cd = 5.0

func _emit_player_fire_hint(msg: String) -> void:
	if control_mode == "player" and _fire_hint_cd <= 0.0:
		_fire_hint_cd = 2.0
		MatchRules.emit_signal("econ_notice", robot_id, msg, false)

func try_fire(spread_rad: float = 0.008) -> bool:
	if not is_alive or fire_cd > 0.0 or MatchRules.match_finished:
		return false
	if overheat_active or permanent_gun_lock:
		_emit_player_fire_hint("本局发射机构已锁定" if permanent_gun_lock else "射击超热，热量归零后恢复")
		return false
	if weakened and buyback_gun_lock_timer <= 0.0:
		_emit_player_fire_hint("虚弱状态禁止开火，请回己方补给区/基地/友方前哨站解除")
		return false
	if buyback_gun_lock_timer > 0.0:
		_emit_player_fire_hint("买活 3s 无敌保护期间禁止开火 (剩余 %.1fs)" % buyback_gun_lock_timer)
		return false
	if tunnel_fold_state != "normal":
		_emit_player_fire_hint("过洞折叠云台期间禁止开火")
		return false
	# Official Sec 5.6.4.9: occupying own active Fortress consumes free reserve ammo BEFORE own hopper!
	var use_fortress_res := MatchRules.is_at_own_active_fortress(self) and MatchRules.get_fortress_reserve_remaining(team) >= 1.0
	if ammo <= 0 and not use_fortress_res:
		if archetype == "tunnel_sentry":
			_emit_player_fire_hint("哨兵弹舱为空！请返回己方补给区领取免费允许发弹量")
		else:
			_emit_player_fire_hint("弹舱为空！请在己方补给区/基地/友方前哨站/制高点按 [O] 补弹")
		return false
	# Enhanced attack = 0 heat infinite burst!
	var heat_cost := 0.0 if (archetype == "tunnel_sentry" and stance == "enh_attack") else 10.0
	if control_mode == "rl_ai" and heat + heat_cost > heat_limit:
		return false

	fire_cd = float(spec["fire_interval"])
	if use_fortress_res:
		MatchRules.consume_fortress_reserve_ammo(team, 1.0)
	else:
		ammo -= 1
	add_shot_heat(heat_cost)
	if MatchRules.is_authority():
		MatchRules.armor.record_shot(team)
	time_since_combat = 0.0
	if archetype != "tunnel_sentry":
		grant_xp(1.0) # Official RMUC 2027: +1 XP per 17mm shot fired!

	var basis := gimbal_pitch_node.global_transform.basis
	var dir := (-basis.z).normalized()
	if spread_rad > 0.0:
		dir = (dir + Vector3(randf_range(-spread_rad, spread_rad), randf_range(-spread_rad, spread_rad), randf_range(-spread_rad, spread_rad))).normalized()

	var spawn_pos := muzzle_node.global_position
	# Inherit chassis linear velocity just like Daedalus projectile.rs:80
	var vel := body_velocity() + dir * float(spec["bullet_speed"])
	if multiplayer.has_multiplayer_peer() and not MatchRules.is_authority():
		# The server echo is only rendered for other players.
		spawn_projectile(spawn_pos, vel, false)
		NetworkManager.rpc_id(1, "server_request_fire", robot_id, spawn_pos, vel)
	else:
		spawn_projectile(spawn_pos, vel, true)
		if multiplayer.has_multiplayer_peer():
			NetworkManager.rpc("client_spawn_visual_projectile", robot_id, team, spawn_pos, vel)
	return true

func spawn_projectile(spawn_pos: Vector3, vel: Vector3, is_auth: bool) -> void:
	var p := PROJECTILE_SCRIPT.new()
	p.velocity = vel
	p.team = team
	p.shooter_id = robot_id
	p.damage = float(spec["bullet_damage"])
	p.authoritative = is_auth
	# The match owns both live and settled balls. F5 and lobby exit
	# clear this root, while a single robot switching seats has no effect.
	var root := get_parent() as Node3D
	p.position = root.to_local(spawn_pos)
	root.add_child(p)
	if DisplayServer.get_name() != "headless":
		_recoil_offset = 0.004
		if is_instance_valid(barrel_visual):
			barrel_visual.position.z = _recoil_offset
		if is_instance_valid(muzzle_flash):
			muzzle_flash.visible = true
			_muzzle_flash_timer = 0.018

func is_stance_decayed() -> bool:
	return archetype == "tunnel_sentry" and normal_stance_used.has(stance) and float(normal_stance_used[stance]) > 180.0

func update_mark(error_m: float) -> void:
	if error_m < 1.6:
		radar_change = maxf(0.0, radar_change) + (1.0 if error_m < 0.8 else 0.5)
	else:
		radar_change = minf(0.0, radar_change) - 0.8
	radar_progress = clampf(radar_progress + radar_change, 0.0, 150.0)

func radar_vulnerability() -> float:
	var value := 0.2 if radar_progress >= 120.0 else (0.15 if radar_progress >= 100.0 else 0.0)
	return value * (2.0 if MatchRules.is_team_double_vulnerable(team) else 1.0)

func get_effective_damage_mult() -> float:
	## RMUC 2027 §5.6.4.1. Use the strongest defense bonus.
	if invuln_timer > 0.0:
		return 0.0
	var def_bonus := 0.0
	var vuln := 0.0
	var enh_def := false
	if archetype == "tunnel_sentry":
		var st: Dictionary = GameConfig.STANCES.get(stance, GameConfig.STANCES["mobile"])
		if stance == "enh_defense":
			enh_def = true
		else:
			var decayed := is_stance_decayed()
			def_bonus = maxf(def_bonus, float(st["def_bonus_decayed"] if decayed else st["def_bonus"]))
		vuln = maxf(vuln, float(st["vuln"]))
	if crossing_def_timer > 0.0 and not MatchRules.buffs_suspended(team):
		var c_def := 0.50 if active_crossing_types.size() >= 2 else 0.25
		def_bonus = maxf(def_bonus, c_def)
	if MatchRules.is_at_central_highland_buff(self):
		def_bonus = maxf(def_bonus, 0.25)
	def_bonus = maxf(def_bonus, MatchRules.get_rune_def_bonus(team))
	if MatchRules.is_at_own_active_fortress(self):
		def_bonus = maxf(def_bonus, 0.50)
	if MatchRules.is_at_own_base_buff(self):
		def_bonus = maxf(def_bonus, 0.50)
	if MatchRules.is_at_own_vantage(self):
		def_bonus = maxf(def_bonus, 0.50)
	# Official RMUC 2027 Tech Core Lv.3 / Lv.4 team defense bonus (25% / 50%)
	def_bonus = maxf(def_bonus, MatchRules.get_tech_core_def_bonus(team))
	def_bonus = 0.99 if enh_def else minf(0.50, def_bonus)
	if MatchRules.is_breaching_enemy_fortress(self):
		vuln = maxf(vuln, 1.00)
	vuln = maxf(vuln, radar_vulnerability())
	return maxf(0.01, 1.0 - def_bonus + vuln)

func apply_infantry_level_stats(grant_hp_delta: bool = true) -> void:
	if archetype == "tunnel_sentry":
		return
	var idx: int = clampi(level - 1, 0, 9)
	var new_max_hp: float = float(GameConfig.INF_POWER_HP[idx])
	if grant_hp_delta and new_max_hp > max_hp and is_alive:
		hp = minf(new_max_hp, hp + (new_max_hp - max_hp))
	max_hp = new_max_hp
	cooling_rate = float(GameConfig.INF_BURST_COOLING[idx])
	heat_limit = float(GameConfig.INF_BURST_HEAT_LIMIT[idx])

func sync_infantry_level(grant_hp_delta: bool = true) -> void:
	if archetype == "tunnel_sentry":
		return
	var cap: int = MatchRules.get_infantry_level_cap(team)
	var old_lv: int = level
	while level < cap and level < 10 and xp >= float(GameConfig.INF_XP_THRESHOLDS[level]):
		level += 1
	if level != old_lv:
		apply_infantry_level_stats(grant_hp_delta)
		MatchRules.emit_signal("econ_notice", robot_id, "%s 升级至 Lv.%d (%d HP / 冷却 %d/s)" % [robot_id, level, int(max_hp), int(cooling_rate)], true)

func grant_xp(raw_xp: float) -> void:
	if archetype == "tunnel_sentry" or raw_xp <= 0.0:
		return
	var cap := MatchRules.get_infantry_level_cap(team)
	if level >= cap:
		return
	var ceiling := float(GameConfig.INF_XP_THRESHOLDS[cap - 1])
	var extra := MatchRules.take_rune_extra_xp(team, minf(raw_xp, maxf(0.0, ceiling - xp - raw_xp)))
	xp = minf(ceiling, xp + raw_xp + extra)
	sync_infantry_level(true)

func _can_climb_ahead(dir: Vector3, probe_dist: float = 0.68, braced := false) -> bool:
	## Strict physical climbability check for Wheel-Leg jumps:
	## 1) Must hit a TRUE vertical step riser (abs(normal.y) < 0.25) -> NEVER jumps on ramps or uneven slopes!
	## 2) Landing point must NOT be on/near Base (1.55m) or Outpost (0.85m)!
	## 3) Peak clearance at y=0.50m & y=0.78m MUST be clear (rejects >0.45m walls/pillars)
	## 4) Check the raised tread, or the top of a low curb before a drop.
	var space := get_world_3d().direct_space_state
	if space == null or dir.length_squared() < 0.01:
		return false
	if is_on_floor() and get_floor_normal().y < 0.94:
		return false # Never trigger step-jumps while driving on a ramp or sloped terrain!
	var dn := Vector3(dir.x, 0.0, dir.z).normalized()
	var ahead_pt := global_position + dn * probe_dist
	# Never jump onto Red/Blue Base or Outpost!
	for b_id in ["R_BASE", "B_BASE"]:
		var bp := GameConfig.get_node_godot_pos(b_id)
		if Vector2(ahead_pt.x - bp.x, ahead_pt.z - bp.z).length() < 1.55:
			return false
	for o_id in ["R_OUTPOST", "B_OUTPOST"]:
		var op := GameConfig.get_node_godot_pos(o_id)
		if Vector2(ahead_pt.x - op.x, ahead_pt.z - op.z).length() < 0.85:
			return false
	# The highland entry has a lower deck behind its lip. Only a roller
	# braced against the riser can push onto that 10 cm higher deck.
	var min_rise := LEG_STEP_MIN_RISE - safe_margin if braced else 0.15
	var max_rise := 0.42
	var hit_vertical_step := false
	for ray_y: float in [0.10, 0.22, 0.34]:
		var q_low := PhysicsRayQueryParameters3D.create(
			global_position + Vector3(0.0, ray_y, 0.0),
			global_position + Vector3(0.0, ray_y, 0.0) + dn * probe_dist,
			1
		)
		q_low.collide_with_areas = false
		var low_hit := space.intersect_ray(q_low)
		if not low_hit.is_empty():
			# Reject ramps/slopes (normal.y >= 0.25); ONLY accept a true vertical step face!
			if absf(float(low_hit["normal"].y)) < 0.25:
				hit_vertical_step = true
				break
	if not hit_vertical_step:
		# On the way down, the 5 cm rim is below the usual rays and the
		# landing is lower than the road. Measure the rim just past its face.
		if control_mode != "player":
			return false
		var low_origin := global_position + Vector3.UP * LEG_CURB_PROBE_HEIGHT
		var curb := space.intersect_ray(PhysicsRayQueryParameters3D.create(low_origin, low_origin + dn * probe_dist, 1))
		if curb.is_empty() or not curb.collider is StaticBody3D or absf(curb.normal.y) >= 0.25:
			return false
		var wall := Vector2(curb.normal.x, curb.normal.z).normalized()
		if not _faces_step(wall, dn, LEG_JUMP_ALIGNMENT):
			return false
		ahead_pt = curb.position + dn * 0.055
		ahead_pt.y = global_position.y
		min_rise = LEG_CURB_PROBE_HEIGHT
		max_rise = 0.10
	for clr_y: float in [0.50, 0.78]:
		var q_clr := PhysicsRayQueryParameters3D.create(
			global_position + Vector3(0.0, clr_y, 0.0),
			global_position + Vector3(0.0, clr_y, 0.0) + dn * (probe_dist + 0.14),
			1
		)
		q_clr.collide_with_areas = false
		if not space.intersect_ray(q_clr).is_empty():
			return false
	var q_land := PhysicsRayQueryParameters3D.create(
		ahead_pt + Vector3(0.0, 0.52, 0.0),
		ahead_pt,
		1
	)
	q_land.collide_with_areas = false
	var land_hit := space.intersect_ray(q_land)
	if land_hit.is_empty():
		return false
	var dy := float(land_hit["position"].y) - global_position.y
	return float(land_hit["normal"].y) >= 0.90 and dy >= min_rise and dy <= max_rise

func _try_ai_step_jump(delta: float, desired_dir: Vector3, next_pt: Vector3) -> void:
	## Wheel-leg AI jumps ONLY over verified climbable 200mm/400mm steps & low tunnel beams (NEVER into unjumpable walls/pillars!).
	var has_target := rl_has_spatial_target or rl_target_node_idx >= 0
	if not bool(spec["can_jump"]) or not has_target or jump_cd > 0.0 or desired_dir.length_squared() < 0.25:
		_ai_wall_block_time = 0.0
		return
	if archetype == "leg_infantry" and (spin_top_enabled or leg_spin_down_timer > 0.0):
		_ai_wall_block_time = 0.0
		return

	# Measure REAL displacement speed (not commanded velocity, which was already set to desired_dir*spd!)
	var real_horiz_spd := Vector2(global_position.x - _ai_prev_pos.x, global_position.z - _ai_prev_pos.z).length() / maxf(delta, 0.001)

	# 1. Proactive Tunnel-Beam Vault: verify clearance at BOTH 0.58m and 0.82m before vaulting!
	var approaching_tunnel := false
	for look_d: float in [0.55, 0.80]:
		var ahead_rm := GameConfig.godot_to_rm(global_position + desired_dir * look_d)
		if GameConfig.Field.in_portal(Vector2(ahead_rm.x, ahead_rm.y)):
			approaching_tunnel = true
			break
	if approaching_tunnel:
		var sp_t := get_world_3d().direct_space_state
		if sp_t != null:
			var clear_vault := true
			for vy: float in [0.58, 0.82]:
				var q_top := PhysicsRayQueryParameters3D.create(
					global_position + Vector3(0.0, vy, 0.0),
					global_position + Vector3(0.0, vy, 0.0) + desired_dir * 0.95,
					1
				)
				q_top.collide_with_areas = false
				if not sp_t.intersect_ray(q_top).is_empty():
					clear_vault = false
					break
			if clear_vault:
				_begin_ai_jump(4.05, 1.05)
				velocity.x = desired_dir.x * _effective_speed() * 0.85
				velocity.z = desired_dir.z * _effective_speed() * 0.85
				_ai_vault_dir = desired_dir
				_ai_vault_timer = 0.65
				_ai_wall_block_time = 0.0
				return

	# 2. Upward NavigationLink3D / Step-Climb Jump: ONLY when verified climbable (<=0.45m step + flat landing deck!)
	var climbing_step := next_pt.y > global_position.y + 0.14
	var blocked_against_step := (is_on_wall() or real_horiz_spd < 0.45) and real_horiz_spd < 0.75
	if not blocked_against_step and not climbing_step:
		_ai_wall_block_time = 0.0
		return
	if climbing_step and _can_climb_ahead(desired_dir, 0.80):
		var step_dy := next_pt.y - global_position.y
		_begin_ai_jump(4.00 if step_dy > 0.25 else float(spec["jump_velocity"]), 1.15)
		velocity.x = desired_dir.x * _effective_speed() * 0.85
		velocity.z = desired_dir.z * _effective_speed() * 0.85
		_ai_wall_block_time = 0.0
		return
	_ai_wall_block_time += delta
	if _ai_wall_block_time < 0.16:
		return
	if not _can_climb_ahead(desired_dir, 0.66):
		return # Wall, pillar, outpost skirt, or >0.45m ledge — NEVER jump into it!
	_begin_ai_jump(float(spec["jump_velocity"]), 1.15)
	velocity.x = desired_dir.x * _effective_speed() * 0.80
	velocity.z = desired_dir.z * _effective_speed() * 0.80
	_ai_wall_block_time = 0.0

func _step_powered_off(delta: float) -> void:
	## Official RMUC In-Place Power-Off: robot stays visible where it died with LEDs dark,
	## settles to ground if airborne and droops the gimbal.
	_dead_droop_alpha = minf(1.0, _dead_droop_alpha + delta * 2.4)
	if not is_on_floor() or velocity.length_squared() > 0.0004:
		velocity.x = lerpf(velocity.x, 0.0, minf(1.0, delta * 8.0))
		velocity.z = lerpf(velocity.z, 0.0, minf(1.0, delta * 8.0))
		if not is_on_floor():
			velocity.y -= 18.0 * delta
		move_and_slide()
		_enforce_above_walkable_floor()
		if is_on_floor():
			velocity = Vector3.ZERO

	if DisplayServer.get_name() == "headless":
		return

	if is_instance_valid(chassis_visual):
		_susp_pitch = lerpf(_susp_pitch, 0.0, minf(1.0, delta * 6.0))
		_susp_roll = lerpf(_susp_roll, 0.0, minf(1.0, delta * 6.0))
		chassis_visual.rotation.x = _susp_pitch
		chassis_visual.rotation.z = _susp_roll
		if not cad_rig.leg:
			chassis_visual.position.y = -0.008 * _dead_droop_alpha

	if is_instance_valid(gimbal_pitch_node):
		var droop_pitch := deg_to_rad(-22.0) * (1.0 - tunnel_fold_alpha)
		gimbal_pitch = lerpf(gimbal_pitch, droop_pitch, minf(1.0, delta * 5.0))
		gimbal_pitch_node.rotation.x = gimbal_pitch
	if is_instance_valid(barrel_visual) and barrel_visual.position.z != 0.0:
		barrel_visual.position.z = lerpf(barrel_visual.position.z, 0.0, minf(1.0, delta * 12.0))

func _set_dead_collision(dead: bool) -> void:
	_wall_normals.clear()
	_rune_shot_pending = false
	_leg_yaw_rate = 0.0
	leg_returning = false
	_jump_buffer_timer = 0.0
	_space_held = Input.is_key_pressed(KEY_SPACE)
	_reset_leg_motion()
	_jump_start_y = NAN
	_reset_stand()
	# A powered-off chassis still blocks traffic until a red card ejects it.
	# Armor stops registering hits in either case.
	collision_layer = 0 if dead and penalty.ejected else 2
	for p in armor_plates:
		if is_instance_valid(p):
			p.collision_layer = 0 if dead else 4

func take_damage(amount: float) -> void:
	apply_damage(amount)

func apply_damage(raw_dmg: float) -> void:
	if not is_alive:
		return
	var actual := roundf(raw_dmg * get_effective_damage_mult())
	var prev_hp := hp
	hp = maxf(0.0, hp - actual)
	var hp_lost := maxf(0.0, prev_hp - hp)
	if hp_lost > 0.0:
		time_since_combat = 0.0
		damage_received += hp_lost
		recent_dmg_taken_2s += hp_lost
		_hit_flinch_pitch = clampf(_hit_flinch_pitch + randf_range(-0.032, 0.032), -0.055, 0.055)
		_hit_flinch_roll = clampf(_hit_flinch_roll + randf_range(-0.032, 0.032), -0.055, 0.055)
	if hp <= 0.0:
		_power_off()

func eject_from_match() -> void:
	hp = 0.0
	_power_off()

func _power_off() -> void:
	clear_crossings()
	MatchRules.contacts.forget(robot_id)
	remote_heal_cd = 0.0
	_heal_remainder = 0.0
	heat = 0.0
	overheat_active = false
	is_alive = false
	weakened = false
	dead_elapsed = 0.0
	buyback_gun_lock_timer = 0.0
	penalty.next_card_s = -1.0
	if penalty.ejected:
		respawn_timer = 0.0
	else:
		var lam := MatchRules.get_logistics_lambda(team)
		var raw_respawn := 10.0 + MatchRules.elapsed_s / 10.0 + 20.0 * float(buyback_count)
		respawn_timer = roundf(raw_respawn / lam)
	velocity = Vector3.ZERO
	auto_aim_active = false
	ext_aim_valid = false
	_spin_held = false
	spin_top_enabled = false
	leg_spin_down_timer = 0.0
	_leg_was_spinning = false
	_wheel_was_spinning = false
	_wheel_spin_exit_timer = 0.0
	_ai_unstuck_timer = 0.0
	_ai_unstuck_dir = Vector3.ZERO
	ai_aim_locked = false
	_ai_locked_enemy_id = ""
	_ai_last_aim_slot_sig = ""
	_ai_smooth_cmd_inited = false
	_ai_close_defense_latch = false
	_set_dead_collision(true)
	if native_accel != null:
		native_accel.reset_ai_slot(ai_aim_slot_id)

func respawn_now(is_buyback: bool = false) -> void:
	_respawn_in_place(is_buyback)

func _respawn_in_place(is_buyback: bool = false) -> void:
	if penalty.ejected:
		return
	is_alive = true
	radar_change = 0.0
	radar_silence = 0.0
	heat = 0.0
	damage_received = 0.0
	other_damage_received = 0.0
	velocity = Vector3.ZERO
	respawn_timer = 0.0
	dead_elapsed = 0.0
	# Official RMUC 2027: Respawn does NOT grant free ammo (Infantry must buy with team gold at legal zones!)
	weakened_invuln_elapsed = 0.0
	if is_buyback:
		hp = max_hp
		weakened = true
		invuln_timer = 3.0
		buyback_gun_lock_timer = 3.0 # Official RMUC 2027 Table 5-7: cannot fire during 3s buyback invuln!
		buyback_boost_timer = 4.0
		buyback_count += 1
	else:
		hp = maxf(1.0, roundf(max_hp * 0.10))
		weakened = true
		invuln_timer = 30.0
		buyback_gun_lock_timer = 0.0
		MatchRules.emit_signal("econ_notice", robot_id, "原地免费复活 (虚弱状态)，请回己方补给/基地/友方前哨站解除!", false)
	_set_dead_collision(false)
	global_position.y += 0.04
	net_target_pos = global_position
	_last_nav_target_idx = -2
	_last_spatial_target_pos = Vector3(999.0, 999.0, 999.0)
	ai_stuck_timer = 0.0
	_ai_wall_block_time = 0.0
	_ai_unstuck_timer = 0.0
	_ai_unstuck_dir = Vector3.ZERO
	_spin_held = false
	spin_top_enabled = false
	leg_spin_down_timer = 0.0
	_leg_was_spinning = false
	_wheel_was_spinning = false
	_wheel_spin_exit_timer = 0.0
	recent_dmg_taken_2s = 0.0
	visible = true

func _resolve_nav_target_pos(node_idx: int) -> Vector3:
	## Route Outpost targets cleanly onto the official Central Highland on-deck maintenance pad (on the CAD deck),
	## and offset Base targets away from the solid central column so NavMesh never slips off cliffs or rams columns!
	var pos := GameConfig.get_node_godot_pos_by_idx(node_idx)
	if node_idx >= 0 and node_idx < GameConfig.nodes.size():
		var nid: String = str(GameConfig.nodes[node_idx].get("id", ""))
		if nid == "R_OUTPOST":
			return GameConfig.rm_to_godot(11.82, 3.78, GameConfig.Field.DECK_HEIGHT)
		elif nid == "B_OUTPOST":
			return GameConfig.rm_to_godot(16.18, 11.22, GameConfig.Field.DECK_HEIGHT)
		elif nid == "R_BASE" or nid == "B_BASE":
			var away := Vector3(global_position.x - pos.x, 0.0, global_position.z - pos.z)
			if away.length_squared() < 0.04:
				away = Vector3(1.0 if nid.begins_with("R_") else -1.0, 0.0, 0.0)
			pos += away.normalized() * 1.35
	return pos

func _sync_wheel_spin_exit_state() -> void:
	## 4-wheel chassis (Sentry / Tunnel Infantry): exiting spin-top triggers a brief 0.45s translation speed dip
	## and immediate momentum damping as the swerve/mecanum wheels re-align from rotation to linear translation.
	if archetype == "leg_infantry":
		return
	if spin_top_enabled:
		_wheel_was_spinning = true
		_wheel_spin_exit_timer = 0.0
	elif _wheel_was_spinning:
		_wheel_was_spinning = false
		_wheel_spin_exit_timer = 0.45
		velocity.x *= 0.62
		velocity.z *= 0.62

func _leg_spin_down_speed_mult() -> float:
	if archetype != "leg_infantry" or leg_spin_down_timer <= 0.0:
		return 1.0
	if leg_spin_down_timer > 0.35:
		return 0.08
	var ramp_t := clampf((0.35 - leg_spin_down_timer) / 0.35, 0.0, 1.0)
	return lerpf(0.08, 0.60, ramp_t)

func chassis_power_limit() -> float:
	var power := float(GameConfig.INF_POWER_W[clampi(level - 1, 0, 9)])
	if archetype == "tunnel_sentry":
		power = 100.0
		if stance == "enh_mobile":
			power = 200.0
		elif stance == "mobile":
			power *= 1.2 if is_stance_decayed() else 1.5
		else:
			power *= 0.5
	return minf(200.0, 2.0 * power) if buyback_boost_timer > 0.0 else power

func _effective_speed() -> float:
	var spd := base_speed_lv1
	if archetype != "tunnel_sentry":
		var pw := chassis_power_limit()
		var p_frac := maxf(0.0, (pw - 60.0) / 40.0)
		spd = base_speed_lv1 * (1.0 + 0.24 * p_frac)
	if archetype == "tunnel_sentry":
		var st: Dictionary = GameConfig.STANCES.get(stance, GameConfig.STANCES["mobile"])
		var decayed := is_stance_decayed()
		spd *= float(st["speed_mult_decayed"] if decayed else st["speed_mult"])
		if buyback_boost_timer > 0.0:
			var unboosted := (120.0 if decayed else 150.0) if stance == "mobile" else (200.0 if stance == "enh_mobile" else 50.0)
			spd *= sqrt(chassis_power_limit() / unboosted)
	# Realistic 4-wheel spin-top power split: translating while spinning loses ~48% linear speed,
	# and exiting spin-top causes a brief 0.45s translation dip (0.55x -> 1.0x) while wheels re-align.
	if archetype != "leg_infantry":
		if spin_top_enabled:
			spd *= 0.52
		elif _wheel_spin_exit_timer > 0.0:
			var exit_t := clampf(_wheel_spin_exit_timer / 0.45, 0.0, 1.0)
			spd *= lerpf(1.0, 0.55, exit_t)
	# Responsive tunnel roll-fold speed profile: brief slowdown to fold -> smooth crawl -> quick unfold
	match tunnel_fold_state:
		"folding":
			spd *= 0.30
		"crawling":
			spd *= 0.78
		"unfolding":
			spd *= 0.55
	spd *= _leg_spin_down_speed_mult()
	return spd

func clear_crossings() -> void:
	cards.interrupt()
	active_crossing_types.clear()
	tunnel_cooling_timer = 0.0
	crossing_def_timer = 0.0

func reward_first_card(kind: String) -> void:
	if not cards.first_rewards.has(kind):
		cards.first_rewards[kind] = true
		grant_xp(300.0)

func _check_tunnel_buff_crossing() -> void:
	if not MatchRules.is_authority():
		return
	if not is_alive or weakened:
		cards.interrupt()
		return
	var p := GameConfig.godot_to_rm(global_position)
	var card := TerrainCards.detect(p)
	if card.is_empty() and MatchRules.on_other_card(self):
		card = "other"
	var kind := cards.sample(card, MatchRules.elapsed_s)
	if kind.is_empty():
		return
	reward_first_card("tunnel" if kind.ends_with("tunnel") else kind)
	# FAQ 41, 46, 72. The cooling buff counts for the combo but never
	# contributes its 120 seconds to the independent defense timer.
	if kind == "crawl_tunnel":
		tunnel_cooling_timer = 120.0
	else:
		crossing_def_timer = maxf(crossing_def_timer, 5.0 if kind == "highway" else 30.0)
		active_crossing_types[kind] = true
	if crossing_def_timer > 0.0 and tunnel_cooling_timer > 0.0:
		active_crossing_types["crawl_tunnel"] = true

func _friendly_callsign() -> String:
	var side_cn := "红" if team == "red" else "蓝"
	match archetype:
		"leg_infantry":
			return "%s3·串联腿" % side_cn
		"tunnel_infantry":
			return "%s4·龟龟" % side_cn
		"tunnel_sentry":
			return "%s7·哨兵" % side_cn
		_:
			return robot_id

func _update_hp_label() -> void:
	if not is_instance_valid(hp_label_3d):
		return
	# Hide floating 3D plate on the locally driven robot so it never blocks TPV/FPV crosshair!
	var hide_self: bool = (control_mode == "player") and (is_instance_valid(cam_fpv) and (cam_fpv.current or (is_instance_valid(cam_tpv) and cam_tpv.current)))
	hp_label_3d.visible = not hide_self
	if hide_self:
		return
	if not is_alive:
		hp_label_3d.modulate = Color(0.56, 0.60, 0.65, 0.88)
		var off_txt := "%s · 已下电 (%.0fs)" % [_friendly_callsign(), ceil(maxf(0.0, respawn_timer))]
		if penalty.ejected:
			off_txt = "%s · 红牌罚下" % _friendly_callsign()
		if off_txt != _last_hp_label_text:
			_last_hp_label_text = off_txt
			hp_label_3d.text = off_txt
		return
	hp_label_3d.modulate = Color(1.0, 0.44, 0.48) if team == "red" else Color(0.42, 0.76, 1.0)
	var wk_tag := " · 虚弱" if weakened else (" · 买活无敌" if buyback_gun_lock_timer > 0.1 else "")
	var lv_tag := (" Lv.%d" % level) if archetype != "tunnel_sentry" else ""
	var st_cn: String = STANCE_CN.get(stance, stance)
	var st_tag := (" [%s]" % st_cn) if archetype == "tunnel_sentry" else ""
	var fold_tag := " [过洞]" if tunnel_fold_state != "normal" else ""
	var show_dbg: bool = false
	var arena: Node = get_tree().current_scene.get_node_or_null("Arena") if is_instance_valid(get_tree().current_scene) else null
	if is_instance_valid(arena) and "show_node_debug" in arena:
		show_dbg = bool(arena.show_node_debug)
	var tgt_tag := (" -> " + rl_target_node_name) if (show_dbg and control_mode == "rl_ai" and rl_target_node_name != "") else ""
	var next_txt := "%s%s%s%s%s%s\n%d / %d HP" % [_friendly_callsign(), lv_tag, st_tag, wk_tag, fold_tag, tgt_tag, int(hp), int(max_hp)]
	if next_txt != _last_hp_label_text:
		_last_hp_label_text = next_txt
		hp_label_3d.text = next_txt

func serialize_state() -> Dictionary:
	var state := {
		"id": robot_id,
		"team": team,
		"archetype": archetype,
		"pos": [global_position.x, global_position.y, global_position.z],
		"spin": spin_top_enabled,
		"cy": chassis_visual.rotation.y if is_instance_valid(chassis_visual) else 0.0,
		"gy": gimbal_yaw,
		"gp": transmitted_pitch(),
		"hp": hp,
		"max_hp": max_hp,
		"heat": heat,
		"ammo": ammo,
		"peace": time_since_combat,
		"heat_limit": heat_limit,
		"cooling": cooling_rate,
		"alive": is_alive,
		"weakened": weakened,
		"invuln": invuln_timer,
		"bb_lock": buyback_gun_lock_timer,
		"level": level,
		"stance": stance,
		"owner": peer_owner_id,
	}
	# Leave room for the live rune and referee data. Missing counters
	# are reset to zero on every snapshot, including a completed delivery.
	if crossing_def_timer > 0.0 or tunnel_cooling_timer > 0.0:
		state["terrain"] = [crossing_def_timer, tunnel_cooling_timer, active_crossing_types.keys()]
	if leg_lift > 0.0:
		state["lift"] = leg_lift
	if stand_lift > 0.0:
		state["stand"] = stand_lift
	if ammo_delivery_s > 0.0:
		state["delivery"] = ammo_delivery_s
	if buyback_boost_timer > 0.0:
		state["boost"] = buyback_boost_timer
	if remote_heal_cd > 0.0:
		state["heal_cd"] = remote_heal_cd
	if remote_heal_uses > 0:
		state["heals"] = remote_heal_uses
	if radar_progress > 0.0:
		state["mark"] = radar_progress
	if overheat_active or permanent_gun_lock:
		state["locked"] = 2 if permanent_gun_lock else 1
	if damage_received > 0.0:
		state["damage"] = damage_received
	if other_damage_received > 0.0:
		state["other_damage"] = other_damage_received
	if penalty.yellow_cards or penalty.next_card_s >= 0.0 or penalty.screen_s > 0.0:
		state["penalty"] = penalty.snapshot()
	if not is_alive:
		state["respawn"] = respawn_timer
	return state

func apply_network_state(d: Dictionary) -> void:
	# Apply the same referee state to locally controlled and remote robots,
	# including the first snapshot received when joining a running match.
	var was_alive := is_alive
	penalty.restore(d.get("penalty", []))
	respawn_timer = float(d.get("respawn", 0.0))
	var p: Array = d.get("pos", [0.0, 0.0, 0.0])
	net_target_pos = Vector3(float(p[0]), float(p[1]), float(p[2]))
	hp = float(d.get("hp", hp))
	max_hp = float(d.get("max_hp", max_hp))
	ammo = int(d.get("ammo", ammo))
	is_alive = bool(d.get("alive", true))
	weakened = bool(d.get("weakened", false))
	invuln_timer = float(d.get("invuln", invuln_timer))
	buyback_gun_lock_timer = float(d.get("bb_lock", buyback_gun_lock_timer))
	level = int(d.get("level", level))
	ammo_delivery_s = float(d.get("delivery", 0.0))
	var terrain: Array = d.get("terrain", [0.0, 0.0, []])
	crossing_def_timer = terrain[0]
	tunnel_cooling_timer = terrain[1]
	active_crossing_types.clear()
	for kind in terrain[2]:
		active_crossing_types[kind] = true
	buyback_boost_timer = float(d.get("boost", 0.0))
	remote_heal_cd = float(d.get("heal_cd", 0.0))
	remote_heal_uses = int(d.get("heals", 0))
	time_since_combat = float(d.get("peace", time_since_combat))
	damage_received = float(d.get("damage", 0.0))
	other_damage_received = float(d.get("other_damage", 0.0))
	heat_limit = float(d.get("heat_limit", heat_limit))
	cooling_rate = float(d.get("cooling", cooling_rate))
	if was_alive != is_alive:
		set_player_spin(false)
		dead_elapsed = 0.0
		visible = true
		_set_dead_collision(not is_alive)
	if was_alive != is_alive or penalty.chassis_s > 0.0:
		global_position = net_target_pos
		velocity = Vector3.ZERO
	if penalty.chassis_s > 0.0:
		spin_top_enabled = false
	heat = float(d.get("heat", heat))
	stance = str(d.get("stance", stance))
	radar_progress = float(d.get("mark", 0.0))
	permanent_gun_lock = d.get("locked", 0) == 2
	overheat_active = d.get("locked", 0) != 0 and heat > 0.0
	if control_mode == "player":
		return
	net_target_leg_lift = float(d.get("lift", 0.0)) if is_alive else 0.0
	net_target_stand_lift = clampf(float(d.get("stand", 0.0)), 0.0, net_target_leg_lift)
	spin_top_enabled = is_alive and penalty.chassis_s <= 0.0 and bool(d.get("spin", false))
	net_target_chassis_yaw = float(d.get("cy", 0.0))
	net_target_gimbal_yaw = float(d.get("gy", 0.0))
	net_target_gimbal_pitch = float(d.get("gp", 0.0))
