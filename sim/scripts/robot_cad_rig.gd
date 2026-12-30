extends RefCounted
## Runtime joints of the two SolidWorks assemblies. The player, AI and network
## still command an upright sight independently of the spinning chassis.

# Vertical hip-to-axle span at the two calf/stop contacts in the 5.4 assembly.
# The GLB's LegLift preview ends early, at 0.282 m.
const LEG_MIN := 0.13267128
const LEG_MAX := 0.327138
const LEG_TRAVEL := LEG_MAX - LEG_MIN
const LEG_WHEEL_RADIUS := 0.060
const LEG_HIP := LEG_MIN + LEG_WHEEL_RADIUS
const LEG_AXLE := Vector3(0, LEG_WHEEL_RADIUS, -0.003728)
# Knee to the tie rod's distal pin in the calf's local YZ plane (mate 同心4).
const LEG_ROD_PIN := Vector2(0.05705254, 0.04712757)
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
const LEG_JOINTS := ["Upper", "Lower", "Crank", "TieRod", "GasBody", "GasShaft"]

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
var _last_lift := -1.0
var _calf_angle := 0.0
var _joints: Array[Node3D] = []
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
		body.position.y = LEG_HIP
		for side in ["L", "R"]:
			for joint in LEG_JOINTS:
				_joints.append(body.find_child(joint + side, true, false))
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
		sight.position = chassis.transform * Vector3(0.0, LEG_HIP + 0.087, 0.0)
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

static func _yz(node: Node3D) -> Vector2:
	return Vector2(node.position.y, node.position.z)

static func _joint_at(end: Vector2, first: Vector2, second: Vector2) -> Vector2:
	# Intersection of the two link circles on the assembled side of the chain.
	var d2 := end.length_squared()
	var along := (first.length_squared() - second.length_squared() + d2) / (2.0 * d2)
	var across := sqrt(maxf(0.0, first.length_squared() / d2 - along * along))
	return end * along + end.orthogonal() * across

func _set_legs(lift: float) -> void:
	if _last_lift == lift:
		return
	_last_lift = lift
	# Local translations are the pin offsets in the fully folded assembly.
	var thigh := _yz(_joints[1])
	var calf := _yz(wheels[0])
	var crank := _yz(_joints[3])
	var rod := thigh + LEG_ROD_PIN - crank
	var sleeve := _yz(_joints[4])
	var shaft := _yz(_joints[5])
	var wheel := Vector2(-lerpf(LEG_MIN, LEG_MAX, lift), thigh.y + calf.y)
	var knee := _joint_at(wheel, thigh, calf)
	var upper := thigh.angle_to(knee)
	_calf_angle = calf.angle_to(wheel - knee)
	var pin := knee + LEG_ROD_PIN.rotated(_calf_angle)
	var driver := _joint_at(pin, crank, rod)
	var drive := crank.angle_to(driver)
	var spring := knee + shaft.rotated(_calf_angle) - sleeve.rotated(upper)
	var gas := (thigh + shaft - sleeve).angle_to(spring)
	var angles := [upper, _calf_angle - upper, drive, rod.angle_to(pin - driver) - drive,
		gas - upper, gas - _calf_angle]
	for j in LEG_JOINTS.size():
		var rotation := Basis(Vector3.RIGHT, angles[j])
		_joints[j].basis = rotation
		_joints[LEG_JOINTS.size() + j].basis = rotation

func pose_legs(lift: float) -> void:
	# May also be called between ticks. Redrawing the linkage must not add
	# another rotation to the wheel encoders.
	if wheels.is_empty():
		return
	_set_legs(clampf(lift, 0.0, 1.0))
	for i in 2:
		var spin := Basis(Vector3.RIGHT, _wheel_phase[i] - _calf_angle)
		wheels[i].basis = spin if i == 0 else spin * Basis(Vector3.BACK, PI)

func update_drive(chassis: Node3D, velocity: Vector3, delta: float, lift := 0.0, stand := 0.0) -> void:
	if leg:
		# Pivot about the axle. For the manual drive, the origin tracks the
		# tire contact plane through both the stroke and the airborne phase.
		var axle := LEG_AXLE - Vector3.UP * (LEG_TRAVEL * stand)
		chassis.position = Basis(Vector3.UP, chassis.rotation.y) * LEG_AXLE - chassis.basis * axle
	if wheels.is_empty():
		return
	var travel := chassis.basis.transposed() * Vector3(velocity.x, 0, velocity.z) * delta
	var turn := 0.0 if is_nan(_last_heading) else angle_difference(_last_heading, chassis.rotation.y)
	_last_heading = chassis.rotation.y
	if leg:
		for i in 2:
			var x := -LEG_WHEEL_X if i == 0 else LEG_WHEEL_X
			_wheel_phase[i] = wrapf(_wheel_phase[i] + (travel.z - turn * x) / LEG_WHEEL_RADIUS, -PI, PI)
		pose_legs(lift)
	elif travel.length_squared() > 1e-12 or absf(turn) > 0.000001:
		for i in wheels.size():
			# These four omni wheels have diagonal local Z axles.
			var step := travel + Vector3.UP.cross(wheels[i].position) * turn
			var distance := step.dot(_wheel_rest[i].z.cross(Vector3.UP))
			_wheel_phase[i] = wrapf(_wheel_phase[i] + distance / 0.07594, -PI, PI)
			wheels[i].basis = _wheel_rest[i] * Basis(Vector3.BACK, _wheel_phase[i])
