extends RefCounted
## Player wheel-leg motion. The collider origin follows the tires. The body
## travels independently during flight, with the leg length set by the motors.

const Rig = preload("res://scripts/robot_cad_rig.gd")
const TRAVEL := Rig.LEG_TRAVEL
const PUSH_TIME := 0.14
const RETRACT_TIME := 0.10
const STEP_RETRACT_TIME := 0.06
const TUCK := (0.150 - Rig.LEG_MIN) / TRAVEL
const BRACE := (0.230 - Rig.LEG_MIN) / TRAVEL
const RELEASE_SPEED := 1.08 # m/s after extending the legs, not from the low stop.
const STEP_TRIGGER := deg_to_rad(-5.5)
const SETTLE_RATE := 32.0

enum Phase { IDLE, PUSH, FLIGHT, ABSORB }
var phase := Phase.IDLE
var lift := 0.0
var body_speed := 0.0
var pitch := 0.0
var sight_offset := 0.0
var loading_step := false
var step_ahead := false
var _elapsed := 0.0
var _initial := 0.0
var _pitch_rate := 0.0
var _stabilized := 0.0
var _impact := 0.0

func start(stand: float) -> void:
	phase = Phase.PUSH
	step_ahead = false
	_elapsed = 0.0
	_initial = stand
	lift = stand
	body_speed = 0.0

func push(delta: float) -> void:
	_elapsed += delta
	# From high stance first make room for a powered stroke. At the lower
	# mechanical stop it starts immediately. End with nonzero release speed.
	var preload_time := _initial * 0.11
	var base := _initial * 0.50
	if _elapsed < preload_time:
		lift = lerpf(_initial, base, smoothstep(0.0, preload_time, _elapsed))
		return
	var duration := PUSH_TIME * sqrt(1.0 - base)
	var u := clampf((_elapsed - preload_time) / duration, 0.0, 1.0)
	lift = lerpf(base, 1.0, smoothstep(0.0, 1.0, u)) + u * u * (u - 1.0) * RELEASE_SPEED * duration / TRAVEL
	if is_equal_approx(u, 1.0):
		lift = 1.0
		phase = Phase.FLIGHT
		_elapsed = 0.0
		body_speed = RELEASE_SPEED

func flight(delta: float, gravity: float) -> float:
	# Subtract the change of leg length from body displacement. Retracting
	# the wheels clears the step without giving the camera a second launch.
	_elapsed += delta
	var old_lift := lift
	var retract_time := STEP_RETRACT_TIME if step_ahead else RETRACT_TIME
	if _elapsed <= retract_time:
		lift = lerpf(1.0, TUCK, smoothstep(0.0, retract_time, _elapsed))
	else:
		lift = lerpf(TUCK, BRACE, smoothstep(0.12, 0.24, _elapsed))
	var travel := body_speed * delta - 0.5 * gravity * delta * delta
	body_speed -= gravity * delta
	return travel + (old_lift - lift) * TRAVEL

func touch_down(blocked_travel: float) -> void:
	# The sweep may end partway through the tick. Consume the remaining
	# descent in the linkage so the sight never snaps upward on contact.
	lift = clampf(lift - blocked_travel / TRAVEL, 0.0, lift)
	_initial = lift * TRAVEL
	_elapsed = 0.0
	phase = Phase.ABSORB

func impact(fall_speed: float) -> float:
	_impact = clampf(fall_speed / 1.7, 0.0, 1.0)
	_pitch_rate -= 3.6 * _impact
	return _impact

func absorb(delta: float) -> void:
	# Critically damped compression, with no suspension travel below the stop.
	_elapsed += delta
	var extension := (_initial + (body_speed + SETTLE_RATE * _initial) * _elapsed) * exp(-SETTLE_RATE * _elapsed)
	lift = maxf(0.0, extension / TRAVEL)
	if lift < 0.005:
		lift = 0.0
		body_speed = 0.0
		phase = Phase.IDLE

func update_pitch(delta: float, drive_accel: float, pulling: bool, yaw_error: float) -> void:
	var target := clampf(-0.009 * drive_accel, -0.08, 0.08)
	if loading_step:
		target = deg_to_rad(-9.0)
	elif pulling:
		target = deg_to_rad(5.5)
	elif phase == Phase.PUSH:
		target = deg_to_rad(lerpf(-5.0, 4.0, smoothstep(0.30, 0.90, lift)))
		if _elapsed < _initial * 0.11:
			target = deg_to_rad(-5.0)
	elif phase == Phase.FLIGHT:
		target = deg_to_rad(lerpf(1.5, -1.5, smoothstep(0.02, 0.24, _elapsed)))
	elif phase == Phase.ABSORB:
		target = deg_to_rad(2.0) * _impact * smoothstep(0.0, 0.06, _elapsed) * (1.0 - smoothstep(0.07, 0.15, _elapsed))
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
