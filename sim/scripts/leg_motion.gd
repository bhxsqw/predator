extends RefCounted
## Player wheel-leg motion. The collider origin follows the tires. The body
## travels independently during flight, with the leg length set by the motors.

const Rig = preload("res://scripts/robot_cad_rig.gd")
const TRAVEL := Rig.LEG_TRAVEL
const LOAD_TIME := 0.040
const HIGH_LOAD_TIME := 0.11
const PUSH_TIME := 0.14
const RETRACT_TIME := 0.10
const STEP_RETRACT_TIME := 0.06
const BRACE_TIME := 0.11
const TUCK := (0.150 - Rig.LEG_MIN) / TRAVEL
const BRACE := (0.230 - Rig.LEG_MIN) / TRAVEL
const RELEASE_SPEED := 1.08 # m/s after extending the legs, not from the low stop.
const BEAM_CLEARANCE := 0.07 # Wheel clearance above the roof before extending to land.
const DESCENT_SCALE := 2.25 # Shorten the drop after the apex of a powered jump only.
const STEP_TRIGGER := deg_to_rad(-5.5)
const HARD_LANDING_SPEED := 2.6
const REBOUND_TRAVEL := 0.009
const REBOUND_TIME := 0.035

enum Phase { IDLE, PUSH, FLIGHT, ABSORB }
var phase := Phase.IDLE
var lift := 0.0
var body_speed := 0.0
var pitch := 0.0
var sight_offset := 0.0
var loading_step := false
var step_ahead := false
var _elapsed := 0.0
var _start_lift := 0.0
var _load_time := 0.0
var _release_speed := RELEASE_SPEED
var _brace_time := BRACE_TIME
var _contact_travel := 0.0
var _compression_time := 0.0
var _pitch_rate := 0.0
var _stabilized := 0.0
var _impact := 0.0

func start(stand: float, beam_rise: float, gravity: float) -> void:
	phase = Phase.PUSH
	step_ahead = beam_rise > 0.0
	_release_speed = RELEASE_SPEED
	_brace_time = BRACE_TIME
	if step_ahead:
		# The linkage supplies the first part of wheel clearance. Only the
		# remaining height needs ballistic lift. Keep the wheels tucked to apex.
		var rise := beam_rise + BEAM_CLEARANCE - (1.0 - TUCK) * TRAVEL
		_release_speed = sqrt(2.0 * gravity * rise)
		_brace_time = _release_speed / gravity
	_elapsed = 0.0
	_start_lift = stand
	_load_time = lerpf(LOAD_TIME, HIGH_LOAD_TIME, stand)
	lift = stand
	body_speed = 0.0

func push(delta: float) -> void:
	_elapsed += delta
	# Load the nose while the tires still carry the body. A fully folded
	# linkage can take torque but cannot compress past its mechanical stop.
	var base := _start_lift * 0.50
	if _elapsed < _load_time:
		lift = lerpf(_start_lift, base, smoothstep(0.0, _load_time, _elapsed))
		return
	var duration := PUSH_TIME * sqrt(1.0 - base)
	var u := clampf((_elapsed - _load_time) / duration, 0.0, 1.0)
	lift = lerpf(base, 1.0, smoothstep(0.0, 1.0, u)) + u * u * (u - 1.0) * _release_speed * duration / TRAVEL
	if is_equal_approx(u, 1.0):
		lift = 1.0
		phase = Phase.FLIGHT
		_elapsed = 0.0
		body_speed = _release_speed

func flight(delta: float, gravity: float) -> float:
	# Subtract the change of leg length from body displacement. Retracting
	# the wheels clears the step without giving the camera a second launch.
	_elapsed += delta
	var old_lift := lift
	var retract_time := STEP_RETRACT_TIME if step_ahead else RETRACT_TIME
	if _elapsed <= retract_time:
		lift = lerpf(1.0, TUCK, smoothstep(0.0, retract_time, _elapsed))
	else:
		lift = lerpf(TUCK, BRACE, smoothstep(_brace_time, _brace_time + 0.09, _elapsed))
	# Split the tick at the apex. Preserve takeoff speed and clearance,
	# then accelerate the descent without a discontinuity in velocity.
	var rise_time := clampf(body_speed / gravity, 0.0, delta)
	var drop_time := delta - rise_time
	var travel := (body_speed - 0.5 * gravity * rise_time) * rise_time
	body_speed -= gravity * rise_time
	travel += (body_speed - 0.5 * gravity * DESCENT_SCALE * drop_time) * drop_time
	body_speed -= gravity * DESCENT_SCALE * drop_time
	return travel + (old_lift - lift) * TRAVEL

func touch_down(blocked_travel: float) -> void:
	# The sweep may end partway through the tick. Consume the remaining
	# descent in the linkage so the sight never snaps upward on contact.
	lift = clampf(lift - blocked_travel / TRAVEL, 0.0, lift)
	_contact_travel = lift * TRAVEL
	# Start compression at the incoming body speed. A quarter of that
	# speed remains for the lower stop to arrest.
	_compression_time = clampf(1.6 * _contact_travel / maxf(-body_speed, 0.1), 0.01, 0.12)
	_elapsed = 0.0
	phase = Phase.ABSORB

func impact(fall_speed: float) -> float:
	_impact = clampf(fall_speed / HARD_LANDING_SPEED, 0.0, 1.0)
	_pitch_rate -= 3.6 * _impact
	return _impact

func drive_authority() -> float:
	# A wheel torque command cannot instantly reverse a loaded chassis.
	if phase != Phase.ABSORB:
		return 1.0
	return 1.0 - 0.84 * _impact * (1.0 - smoothstep(0.0, 0.15, _elapsed))

func absorb(delta: float) -> float:
	# The tires stay planted through compression and a single small rebound.
	# Report the stop impulse once, independently of first tire contact.
	var compressing := _elapsed < _compression_time
	_elapsed += delta
	if _elapsed < _compression_time:
		var u := _elapsed / _compression_time
		lift = _contact_travel * (1.0 - u) * (1.0 - 0.6 * u) / TRAVEL
		return 0.0
	if compressing:
		# Keep one sample at the stop even when the contact splits a tick.
		lift = 0.0
		return _impact
	var t := (_elapsed - _compression_time) / REBOUND_TIME
	var rebound := minf(REBOUND_TRAVEL * _impact, _contact_travel)
	lift = rebound * t * exp(1.0 - t) * (1.0 - smoothstep(3.0, 5.0, t)) / TRAVEL
	if t >= 5.0:
		lift = 0.0
		body_speed = 0.0
		phase = Phase.IDLE
	return 0.0

func update_pitch(delta: float, drive_accel: float, pulling: bool, yaw_error: float) -> void:
	var target := clampf(-0.009 * drive_accel, -0.08, 0.08)
	if loading_step:
		target = deg_to_rad(-9.0)
	elif pulling:
		target = deg_to_rad(5.5)
	elif phase == Phase.PUSH:
		target = deg_to_rad(lerpf(-5.5, 4.0, smoothstep(0.30, 0.90, lift)))
		if _elapsed < _load_time:
			target = deg_to_rad(-5.5)
	elif phase == Phase.FLIGHT:
		target = deg_to_rad(lerpf(1.5, -1.5, smoothstep(0.02, 0.24, _elapsed)))
	elif phase == Phase.ABSORB:
		var recovery := _elapsed - _compression_time
		var kick := lerpf(-5.0, 3.0, smoothstep(-0.018, 0.018, recovery))
		target = deg_to_rad(kick) * _impact * (1.0 - smoothstep(0.04, 0.12, recovery))
	# A damped body response and finite pitch compensation leave a short
	# disturbance in the sight. Never modify the driver's mouse setpoint.
	var count := maxi(1, ceili(delta / 0.005))
	var dt := delta / count
	for i in count:
		_pitch_rate += (37.0 * 37.0 * (target - pitch) - 44.0 * _pitch_rate) * dt
		pitch += _pitch_rate * dt
	# The gimbal can compensate for regular wheel torque much faster than
	# for a collision or a stroke of the linkage.
	var response := 0.016 if phase == Phase.IDLE and not loading_step and not pulling else 0.065
	_stabilized = lerpf(_stabilized, pitch, 1.0 - exp(-delta / response))
	sight_offset = clampf((pitch - _stabilized) * cos(yaw_error), -0.10, 0.10)
