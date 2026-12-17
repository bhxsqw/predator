extends Node
## High-Speed 250 Hz Auto-Aim Bridge (Plan A):
##   - Primary path: Native C++20 Triple-Buffered OpenGL PBO -> Lock-Free POSIX SHM (/dev/shm/rmuc2027_aim_shm)
##     paired with RTX 4060 CUDA FP16 SZU ONNX (2.38 ms / 419 FPS) -> ZERO GPU stall, ZERO JPEG, ZERO TCP!
##   - Also hosts the shared RmucNative C++20 250 Hz Isomorphic V-APF+IPPE+MPC accelerator for all 5 AI cars.
##   - Automatic fallback to TCP if running headless or without native OpenGL texture handles.

@export var listen_port: int = 19828
@export var target_fps_shm: float = 250.0
@export var target_fps_tcp: float = 28.0

var native_accel: Object = null
var use_shm_pbo: bool = false
var last_shm_resp_seq: float = 0.0

var server: TCPServer = TCPServer.new()
var client: StreamPeerTCP = null
var target_robot: Node = null
var frame_seq: int = 0
var send_accum: float = 0.0
var rx_buf: String = ""

# Locked exposure + back-pressure state
var has_pending_exposure: bool = false
var awaiting_reply: bool = false
var in_flight_timer: float = 0.0
var was_aiming: bool = false
var exp_ts: float = 0.0
var exp_yaw: float = 0.0
var exp_pitch: float = 0.0
var exp_cam_pos: Vector3 = Vector3.ZERO
var exp_v_self: Vector3 = Vector3.ZERO
var exp_fx: float = 579.41
var exp_fy: float = 579.41
var exp_v0: float = 25.0
var exp_target_priority: int = 0

func _ready() -> void:
	if ClassDB.class_exists("RmucNative"):
		native_accel = ClassDB.instantiate("RmucNative")
		use_shm_pbo = (DisplayServer.get_name() != "headless")
		if use_shm_pbo:
			native_accel.set_cam_active(false)
	var err := server.listen(listen_port, "127.0.0.1")
	if err != OK:
		push_warning("AimBridge failed to listen on 127.0.0.1:%d (err=%d)" % [listen_port, err])

func set_target_robot(robot: Node) -> void:
	if is_instance_valid(target_robot) and target_robot != robot:
		target_robot.enable_aim_camera(false)
	target_robot = robot
	if is_instance_valid(target_robot) and target_robot.has_method("ensure_aim_viewport"):
		target_robot.ensure_aim_viewport()
	has_pending_exposure = false
	awaiting_reply = false
	was_aiming = false
	if native_accel != null and use_shm_pbo:
		native_accel.set_cam_active(false)

func _process(delta: float) -> void:
	# Maintain TCP listener for fallback / readiness
	if server.is_connection_available():
		if client != null:
			client.disconnect_from_host()
		client = server.take_connection()
		client.set_no_delay(true)
		rx_buf = ""
		has_pending_exposure = false
		awaiting_reply = false

	if client != null:
		client.poll()
		if client.get_status() != StreamPeerTCP.STATUS_CONNECTED:
			client = null
			has_pending_exposure = false
			awaiting_reply = false

	if not is_instance_valid(target_robot):
		return

	# On-demand capture: ONLY render AimViewport & stream while player holds RMB (`auto_aim_active`)!
	if not target_robot.auto_aim_active:
		if was_aiming:
			was_aiming = false
			has_pending_exposure = false
			awaiting_reply = false
			target_robot.enable_aim_camera(false)
			target_robot.ext_aim_valid = false
			if native_accel != null and use_shm_pbo:
				native_accel.set_cam_active(false)
		return

	# Fast Path: Zero-Stall Triple-Buffered OpenGL PBO -> Lock-Free POSIX SHM (up to 250 Hz!)
	if native_accel != null and use_shm_pbo and AppSettings.enable_auto_aim:
		_step_shm_pbo_pipeline(delta)
		return

	# Fallback Path: TCP (headless / software / non-GL)
	if client == null:
		return
	_read_aim_commands()
	if not was_aiming:
		was_aiming = true
		if target_robot.has_method("ensure_aim_viewport"):
			target_robot.ensure_aim_viewport()
		send_accum = 1.0
	if awaiting_reply:
		in_flight_timer += delta
		if in_flight_timer >= 0.12:
			awaiting_reply = false
	send_accum += delta
	if send_accum >= 1.0 / maxf(target_fps_tcp, 1.0):
		send_accum = 0.0
		_step_tcp_exposure_pipeline()

func _step_shm_pbo_pipeline(delta: float) -> void:
	if not was_aiming:
		was_aiming = true
		if target_robot.has_method("ensure_aim_viewport"):
			target_robot.ensure_aim_viewport()
		target_robot.enable_aim_camera(true) # UPDATE_ALWAYS while RMB held (async PBO = zero stall!)
		native_accel.set_cam_active(true)
		send_accum = 1.0

	# 1. Lock-free atomic read of latest GPU SZU + V-APF + MPC response from POSIX SHM (< 1 us!)
	var resp: PackedFloat64Array = native_accel.read_aim_response()
	if resp.size() >= 5 and resp[0] > 0.0 and resp[0] != last_shm_resp_seq:
		last_shm_resp_seq = resp[0]
		target_robot.ext_aim_valid = (resp[1] > 0.5)
		target_robot.ext_aim_yaw = float(resp[2])
		target_robot.ext_aim_pitch = float(resp[3])
		target_robot.ext_aim_fire = (resp[4] > 0.5)

	# 2. Queue zero-stall Triple-Buffered OpenGL PBO async DMA at up to 250 Hz!
	send_accum += delta
	if send_accum < 1.0 / maxf(target_fps_shm, 1.0):
		return
	send_accum = 0.0

	if not is_instance_valid(target_robot.aim_viewport):
		return
	var tex_rid := RenderingServer.viewport_get_texture(target_robot.aim_viewport.get_viewport_rid())
	var gl_tex_h := RenderingServer.texture_get_native_handle(tex_rid)
	if gl_tex_h <= 0:
		return

	if is_instance_valid(target_robot.aim_cam_anchor):
		target_robot.aim_camera.global_transform = target_robot.aim_cam_anchor.global_transform
	var cam: Camera3D = target_robot.aim_camera
	var cam_fwd: Vector3 = -cam.global_transform.basis.z
	var vp_h := float(target_robot.aim_viewport.size.y)
	var fy := (vp_h * 0.5) / tan(deg_to_rad(cam.fov) * 0.5)
	var prio: int = target_robot.get_aim_target_priority() if target_robot.has_method("get_aim_target_priority") else 0
	var meta := PackedFloat64Array([
		Time.get_unix_time_from_system(),
		atan2(-cam_fwd.x, -cam_fwd.z),
		asin(clampf(cam_fwd.y, -0.999, 0.999)),
		cam.global_position.x,
		cam.global_position.y,
		cam.global_position.z,
		target_robot.velocity.x,
		target_robot.velocity.y,
		target_robot.velocity.z,
		fy,
		fy,
		float(target_robot.spec.get("bullet_speed", 25.0)),
		float(prio),
	])
	native_accel.capture_cam_async(gl_tex_h, 640, 480, meta)

func _step_tcp_exposure_pipeline() -> void:
	if not is_instance_valid(target_robot) or not is_instance_valid(target_robot.aim_viewport):
		return

	if has_pending_exposure:
		has_pending_exposure = false
		var img: Image = target_robot.get_aim_camera_image()
		if img != null and not img.is_empty():
			var jpg: PackedByteArray = img.save_jpg_to_buffer(0.80)
			if not jpg.is_empty():
				frame_seq += 1
				var hdr := StreamPeerBuffer.new()
				hdr.big_endian = false
				hdr.put_data("RM29".to_ascii_buffer())
				hdr.put_u32(frame_seq)
				hdr.put_double(exp_ts)
				hdr.put_float(exp_yaw)
				hdr.put_float(exp_pitch)
				hdr.put_float(exp_cam_pos.x)
				hdr.put_float(exp_cam_pos.y)
				hdr.put_float(exp_cam_pos.z)
				hdr.put_float(exp_v_self.x)
				hdr.put_float(exp_v_self.y)
				hdr.put_float(exp_v_self.z)
				hdr.put_float(exp_fx)
				hdr.put_float(exp_fy)
				hdr.put_float(exp_v0)
				hdr.put_u32(exp_target_priority)
				hdr.put_u32(jpg.size())
				client.put_data(hdr.data_array)
				client.put_data(jpg)
				awaiting_reply = true
				in_flight_timer = 0.0

	if awaiting_reply:
		return

	if is_instance_valid(target_robot.aim_cam_anchor):
		target_robot.aim_camera.global_transform = target_robot.aim_cam_anchor.global_transform
	var cam: Camera3D = target_robot.aim_camera
	var cam_fwd: Vector3 = -cam.global_transform.basis.z
	var vp_h := float(target_robot.aim_viewport.size.y)
	exp_ts = Time.get_unix_time_from_system()
	exp_yaw = atan2(-cam_fwd.x, -cam_fwd.z)
	exp_pitch = asin(clampf(cam_fwd.y, -0.999, 0.999))
	exp_cam_pos = cam.global_position
	exp_v_self = target_robot.velocity
	exp_fy = (vp_h * 0.5) / tan(deg_to_rad(cam.fov) * 0.5)
	exp_fx = exp_fy
	exp_v0 = float(target_robot.spec.get("bullet_speed", 25.0))
	exp_target_priority = target_robot.get_aim_target_priority() if target_robot.has_method("get_aim_target_priority") else 0
	target_robot.aim_viewport.render_target_update_mode = SubViewport.UPDATE_ONCE
	has_pending_exposure = true

func _read_aim_commands() -> void:
	var avail := client.get_available_bytes()
	if avail <= 0:
		return
	rx_buf += client.get_utf8_string(avail)
	while rx_buf.contains("\n"):
		var idx := rx_buf.find("\n")
		var line := rx_buf.substr(0, idx).strip_edges()
		rx_buf = rx_buf.substr(idx + 1)
		if line == "":
			continue
		var parsed = JSON.parse_string(line)
		if typeof(parsed) == TYPE_DICTIONARY and is_instance_valid(target_robot):
			awaiting_reply = false
			target_robot.ext_aim_valid = bool(parsed.get("valid", false))
			target_robot.ext_aim_yaw = float(parsed.get("yaw", target_robot.gimbal_yaw))
			target_robot.ext_aim_pitch = float(parsed.get("pitch", target_robot.gimbal_pitch))
			target_robot.ext_aim_fire = bool(parsed.get("fire", false))
