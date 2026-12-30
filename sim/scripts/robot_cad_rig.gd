extends RefCounted
## Runtime joints of the two SolidWorks assemblies. The player, AI and network
## still command an upright sight independently of the spinning chassis.

const LEG_HIP := 0.292
const LEG_YAW := LEG_HIP + 0.087
const GUI_YAW := 0.12951448
const FOLD_DROP := 0.022
const GUI_PITCH := Vector3(0.0, 0.22175, -0.10730069)
const LEG_PITCH := Vector3(0.0, 0.121, 0.0)
const LEG_MUZZLE := 0.174625
const GUI_MUZZLE := 0.18372931
# Optical centres estimated from the operator feed. The side industrial
# camera and VT02 radio in the assemblies are not the driver's lens.
# Both offsets are relative to the moving pitch axle, above and aft of SM01.
const LEG_VIDEO := Vector3(0, 0.052, -0.089)
const GUI_VIDEO := Vector3(0, 0.058, -0.078)
const PARK_PITCH := deg_to_rad(-24.8)
const PARK_HEADING := PI * 0.5 + PARK_PITCH
const LEG_WHEEL_X := 0.2094
const LEG_TRACKS := ["UpperL", "LowerL", "CrankL", "TieRodL", "GasBodyL", "GasShaftL"]

var leg: bool
var yaw: Node3D
var pitch: Node3D
var barrel: Node3D
var wheels: Array[Node3D] = []
var _small: Node3D
var _roll: Node3D
var _driver: Node3D
var _crank: Node3D
var _link: Node3D
var _trim := 0.0
var _last_heading := NAN
var _extension := 0.0
var _lift: Animation
var _height_track: int
var _rot_tracks := PackedInt32Array()
var _joints: Array[Node3D] = []
var _last_height := PackedFloat32Array([-1.0, -1.0])
var _wheel_phase := PackedFloat32Array()
var _wheel_rest: Array[Basis] = []

func _init(model: Node3D, is_leg: bool) -> void:
	leg = is_leg
	if model == null:
		return # Dedicated server only needs the same sight and plate transforms.
	var body: Node3D = model.find_child("Chassis", true, false)
	var player: AnimationPlayer = model.get_node("AnimationPlayer")
	player.active = false # Never run the showroom timeline in a match.
	if leg:
		yaw = body.get_node("GimbalYaw")
		pitch = yaw.get_node("GimbalPitch")
		barrel = pitch.get_node("GimbalHead")
		_lift = player.get_animation("LegLift")
		var root := player.get_node(player.root_node)
		_height_track = _lift.find_track(root.get_path_to(body), Animation.TYPE_POSITION_3D)
		for side in ["L", "R"]:
			for left in LEG_TRACKS:
				var joint: Node3D = body.find_child(left.trim_suffix("L") + side, true, false)
				_joints.append(joint)
				if side == "L":
					_rot_tracks.append(_lift.find_track(root.get_path_to(joint), Animation.TYPE_ROTATION_3D))
			wheels.append(body.find_child("Wheel" + side, true, false))
	else:
		yaw = body.get_node("BigYaw")
		_roll = yaw.get_node("RollFold")
		_driver = yaw.get_node("RollDriver")
		_small = _roll.get_node("SmallYaw")
		pitch = _small.get_node("Pitch")
		_crank = _small.get_node("PitchCrank")
		_link = pitch.get_node("PitchLink")
		barrel = pitch
		for wheel_name in ["WheelFL", "WheelFR", "WheelRR", "WheelRL"]:
			var wheel: Node3D = body.get_node(wheel_name)
			wheels.append(wheel)
			_wheel_rest.append(wheel.basis)
	_wheel_phase.resize(wheels.size())

func update_gimbal(chassis: Node3D, sight: Node3D, elevation: Node3D, fold: float, delta: float) -> void:
	# Update the physics sight independently of the interpolated camera.
	if leg:
		sight.position = chassis.transform * Vector3(0.0, LEG_YAW, 0.0)
		elevation.position = LEG_PITCH
	else:
		var error := angle_difference(chassis.rotation.y, sight.rotation.y)
		_trim = lerpf(_trim, clampf(error, -0.32, 0.32), minf(1.0, delta * 16.0))
		var align := smoothstep(0.0, 0.42, fold)
		sight.position = chassis.transform * Vector3(0, GUI_YAW - FOLD_DROP * align, 0)
		elevation.position = GUI_PITCH.rotated(Vector3.UP, -_trim * (1.0 - align))
		elevation.position.y = lerpf(GUI_PITCH.y, 0.062, smoothstep(0.0, 0.66, fold))
	pose_head(chassis, sight, elevation.rotation.x, fold)

static func fold_roll(fold: float) -> float:
	return PI * 0.5 * smoothstep(0.18, 0.96, fold)

func pose_head(chassis: Node3D, sight: Node3D, elevation: float, fold: float) -> void:
	# Also called between physics ticks. Do not modify the muzzle or aim sensor.
	if not yaw:
		return
	var relative := chassis.basis.transposed() * sight.basis
	if leg:
		yaw.basis = relative
		pitch.rotation.x = elevation
		return
	var align := smoothstep(0.0, 0.42, fold)
	yaw.position.y = GUI_YAW - FOLD_DROP * align
	_small.rotation.y = _trim * (1.0 - align)
	_roll.rotation.z = fold_roll(fold)
	_driver.rotation.z = _roll.rotation.z * 1.25
	var angle := lerpf(elevation, PARK_PITCH, _roll.rotation.z / (PI * 0.5))
	pitch.rotation.x = angle
	_crank.rotation.x = angle
	_link.rotation.x = -angle
	# Once on its side the pitch motor steers horizontally. Counter that
	# heading at BigYaw so the driver still sees the exit while holding W.
	var axis := _roll.basis * _small.basis * pitch.basis.z
	yaw.basis = relative * Basis(Vector3.UP, -atan2(axis.x, axis.z))

func _set_leg(side: int, height: float) -> void:
	# Invert the monotone extension of LegLift (1.75..3.25 s) using the
	# imported height samples, so linkages stay closed at intermediate poses.
	if absf(_last_height[side] - height) < 0.0001:
		return
	_last_height[side] = height
	var lo := _lift.track_find_key(_height_track, 1.75, Animation.FIND_MODE_NEAREST)
	var hi := _lift.track_find_key(_height_track, 3.25, Animation.FIND_MODE_NEAREST)
	while hi - lo > 1:
		var mid := (lo + hi) >> 1
		if _lift.track_get_key_value(_height_track, mid).y < height:
			lo = mid
		else:
			hi = mid
	var h0: float = _lift.track_get_key_value(_height_track, lo).y
	var h1: float = _lift.track_get_key_value(_height_track, hi).y
	var time := lerpf(_lift.track_get_key_time(_height_track, lo), _lift.track_get_key_time(_height_track, hi),
		clampf(inverse_lerp(h0, h1, height), 0.0, 1.0))
	for j in _rot_tracks.size():
		_joints[side * LEG_TRACKS.size() + j].quaternion = _lift.rotation_track_interpolate(_rot_tracks[j], time)

func update_drive(chassis: Node3D, velocity: Vector3, grounded: bool, delta: float) -> void:
	if wheels.is_empty():
		return
	var travel := chassis.basis.transposed() * Vector3(velocity.x, 0, velocity.z) * delta
	var turn := 0.0 if is_nan(_last_heading) else angle_difference(_last_heading, chassis.rotation.y)
	_last_heading = chassis.rotation.y
	if leg:
		var target := 0.047 if velocity.y > 0.6 else (-0.054 if velocity.y > -0.8 else -0.022)
		_extension = 0.0 if grounded else move_toward(_extension, target, delta * 0.95)
		for i in 2:
			var x := -LEG_WHEEL_X if i == 0 else LEG_WHEEL_X
			# Solve the two sides independently under roll. No node scaling.
			var height := LEG_HIP + _extension + chassis.position.y + chassis.basis.x.y * x
			_set_leg(i, clampf(height, 0.193, 0.342))
			var k := i * LEG_TRACKS.size()
			var axle := _joints[k].rotation.x + _joints[k + 1].rotation.x
			_wheel_phase[i] = wrapf(_wheel_phase[i] + (travel.z - turn * x) / 0.060, -PI, PI)
			var spin := Basis(Vector3.RIGHT, _wheel_phase[i] - axle)
			wheels[i].basis = spin if i == 0 else spin * Basis(Vector3.BACK, PI)
	elif travel.length_squared() > 1e-12 or absf(turn) > 0.000001:
		for i in wheels.size():
			# These four omni wheels have diagonal local Z axles.
			var step := travel + Vector3.UP.cross(wheels[i].position) * turn
			var distance := step.dot(_wheel_rest[i].z.cross(Vector3.UP))
			_wheel_phase[i] = wrapf(_wheel_phase[i] + distance / 0.07594, -PI, PI)
			wheels[i].basis = _wheel_rest[i] * Basis(Vector3.BACK, _wheel_phase[i])
