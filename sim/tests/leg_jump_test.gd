extends Node3D
## Exercise Space and WASD against the real arena floor, including first contact.

const Robot = preload("res://scripts/robot_controller.gd")
const Terrain = preload("res://scripts/arena_terrain.gd")
const Controls = preload("res://scripts/operator_controls.gd")
var failures := 0

func _check(ok: bool, message: String) -> void:
	if not ok:
		failures += 1
		push_error(message)

func _key(code: Key, pressed: bool) -> void:
	var event := InputEventKey.new()
	event.keycode = code
	event.pressed = pressed
	Input.parse_input_event(event)
	Input.flush_buffered_events()

func _ready() -> void:
	MatchRules.set_physics_process(false)
	Terrain.new().build(self)
	await _check_heading()
	await _jump(KEY_NONE)
	await _jump(KEY_S)
	await _jump(KEY_D)
	await _jump_onto_step()
	await _jump_short_of_step()
	print("Leg jump checks complete, failures=", failures)
	get_tree().quit(1 if failures else 0)

func _check_heading() -> void:
	var car := Robot.new()
	car.archetype = "leg_infantry"
	car.gimbal_yaw = PI * 0.5
	car.position = GameConfig.rm_to_godot(8.55, 7.0, 0.03)
	add_child(car)
	var hz := Engine.physics_ticks_per_second
	for i in roundi(0.3 * hz):
		await get_tree().physics_frame
	# Same final sight heading for both turns. Only the flick should switch ends.
	for i in hz * 2:
		car.apply_mouse_look(Vector2(PI / hz, 0), 1.0)
		await get_tree().physics_frame
		_check(not car.leg_reversed and absf(angle_difference(car.chassis_visual.rotation.y, car.gimbal_yaw)) < 0.2, "Lost slow follow")
	for i in roundi(0.2 * hz):
		await get_tree().physics_frame
	car.apply_mouse_look(Vector2(PI, 0), 1.0)
	var aim := car.gimbal_yaw
	await get_tree().physics_frame
	_check(car.leg_reversed and cos(car.chassis_visual.rotation.y - aim) < -0.99, "Flick did not select the rear")
	car.toggle_stand()
	_key(KEY_W, true)
	for i in hz:
		await get_tree().physics_frame
	_check(car.is_on_wall() and not car.climbing_step() and car.stand_high, "Backed up a step")
	_key(KEY_SPACE, true)
	await get_tree().physics_frame
	_check(car.is_on_floor() and car.jump_cd == 0.0, "Jumped with the tail forward")
	_key(KEY_W, false)
	var controls := Controls.new()
	var x := InputEventKey.new()
	x.keycode = KEY_X
	x.pressed = true
	controls.handle_key(x, car)
	_check(car.leg_returning and not car.leg_reversed, "X did not request FRONT")
	for i in roundi(0.5 * hz):
		await get_tree().physics_frame
	_check(not car.leg_returning and absf(angle_difference(car.chassis_visual.rotation.y, aim)) < 0.01, "X return failed")
	_check(car.gimbal_yaw == aim and car.jump_cd == 0.0, "X turned the sight or replayed a blocked jump")
	_key(KEY_SPACE, false)
	controls.handle_key(x, car)
	await get_tree().physics_frame
	_check(not car.leg_reversed and not car.leg_returning, "X toggled a forward car")
	_key(KEY_S, true)
	_key(KEY_SPACE, true)
	await get_tree().physics_frame
	_check(car.jump_cd == 0.0, "Jumped while reversing in FRONT")
	_key(KEY_SPACE, false)
	_key(KEY_S, false)
	# A quick swipe usually arrives over several ticks. Check both switches,
	# and reject a jump during the lag before the first switch.
	var swipe := maxi(2, roundi(0.06 * hz))
	for turn in 2:
		for i in swipe:
			car.apply_mouse_look(Vector2(PI / swipe, 0), 1.0)
			if i == swipe / 2:
				_key(KEY_SPACE, true)
			await get_tree().physics_frame
			_key(KEY_SPACE, false)
		for i in roundi(0.2 * hz):
			await get_tree().physics_frame
		_check(car.leg_reversed == (turn == 0) and car.jump_cd == 0.0, "Fast turn switched incorrectly or replayed a jump")
	car.queue_free()

func _jump(air_key: Key) -> void:
	var car := Robot.new()
	car.archetype = "leg_infantry"
	car.gimbal_yaw = -PI * 0.5
	car.position = GameConfig.rm_to_godot(3.5, 7.0, 0.03)
	add_child(car)
	var hz := Engine.physics_ticks_per_second
	for i in roundi(0.3 * hz):
		await get_tree().physics_frame
	_key(KEY_W, true)
	for i in roundi(0.48 * hz):
		await get_tree().physics_frame
		if i == 0:
			_check(car.velocity.x > 0 and car.velocity.x * hz < 12, "Drive started with a speed spike")
	var speed := car.velocity.x
	var start := car.position
	_check(car.is_on_floor() and speed > 0.98 * car._effective_speed(), "Run-up did not reach cruising speed")
	_key(KEY_SPACE, true)
	await get_tree().physics_frame
	_key(KEY_SPACE, false)
	_key(KEY_W, false)
	_check(car.is_on_floor() and car.leg_lift == 0.0 and car._legs.pitch < 0.0, "Motor load should dip the nose at the low stop")
	if air_key != KEY_NONE:
		_key(air_key, true)
	var peak := 0.0
	var body_peak := 0.0
	var extended := 0.0
	var takeoff := 0.0
	var landed := 0.0
	var landing_speed := 0.0
	for i in roundi(0.65 * hz):
		var incoming := car.velocity
		var body_speed := car.body_velocity().y
		await get_tree().physics_frame
		var elapsed := (i + 2.0) / hz
		peak = maxf(peak, car.position.y - start.y)
		body_peak = maxf(body_peak, car.position.y - start.y + car.leg_lift * Robot.LegMotion.TRAVEL)
		if takeoff == 0.0 and car.is_on_floor():
			extended = maxf(extended, car.leg_lift)
			if elapsed <= 0.04:
				_check(car.leg_lift < 0.001, "Launched before loading the linkage")
			_check(absf(car.position.y - start.y) < 0.015, "Tires moved up during extension")
			continue
		if not car.is_on_floor():
			if takeoff == 0.0:
				takeoff = elapsed
			_check(absf(car.velocity.x - speed) < 0.02 and absf(car.velocity.z) < 0.01, "Airborne drive changed momentum")
			_check(absf(car.body_velocity().y - car._legs.body_speed) < 0.25, "Wheel retraction accelerated the gun")
			continue
		landed = elapsed
		landing_speed = -body_speed
		_check(landing_speed > 2.1 and landing_speed < 2.9, "Unexpected body descent speed")
		_check(car.velocity.x > 0.66 * incoming.x and car.velocity.x < 0.76 * incoming.x, "Unexpected speed loss at landing")
		_check(car.leg_lift > 0.20 and car.leg_lift <= 0.51, "No compression travel at first contact")
		break
	var flight := landed - takeoff
	_check(extended > 0.99 and takeoff >= 0.18 and takeoff <= 0.21, "Extension did not finish on the floor")
	_check(peak > 0.22 and peak < 0.255 and body_peak > 0.24 and body_peak < 0.27, "Jump clearance changed")
	_check(flight >= 0.20 and flight <= 0.25, "Unexpected flight time")
	var key_name := "coast" if air_key == KEY_NONE else OS.get_keycode_string(air_key)
	var contact_speed := car.velocity.x
	var compressed := 0.0
	var rebound := 0.0
	var settling := false
	for i in roundi(0.3 * hz):
		var extension := car.leg_lift
		await get_tree().physics_frame
		_check(car.is_on_floor() and car.stand_lift == car.leg_lift, "Tires lifted during recovery")
		if i + 1 == roundi(0.05 * hz):
			_check(car.velocity.x >= 0.8 * contact_speed and absf(car.velocity.z) < 0.20, "Wheels regained full authority on contact")
			if air_key != KEY_NONE:
				_key(air_key, false)
		if compressed == 0.0:
			_check(car.leg_lift <= extension, "Rebound before reaching the stop")
			if car.leg_lift == 0.0:
				compressed = (i + 1.0) / hz
		else:
			rebound = maxf(rebound, car.leg_lift * Robot.LegMotion.TRAVEL)
			if car.leg_lift < extension:
				settling = true
			_check(not settling or car.leg_lift <= extension, "Repeated suspension bounce")
	_check(compressed >= 0.025 and compressed < 0.08 and rebound > 0.005 and rebound < 0.012, "Expected one short, damped return")
	print("%s apex %.3f m, air %.3f s, impact %.2f m/s, compression %.3f s, return %.3f m" % [key_name, peak, flight, landing_speed, compressed, rebound])
	_check(car.leg_lift == 0.0, "Legs did not return to low stance")
	_check(car.velocity.length() < 0.01, "Chassis kept sliding after braking")
	car.queue_free()

func _jump_onto_step() -> void:
	var car := Robot.new()
	car.archetype = "leg_infantry"
	car.gimbal_yaw = -PI * 0.5
	car.position = GameConfig.rm_to_godot(8.0, 7.0, 0.03)
	add_child(car)
	var hz := Engine.physics_ticks_per_second
	for i in roundi(hz * 0.32):
		await get_tree().physics_frame
	_key(KEY_W, true)
	for i in hz:
		await get_tree().physics_frame
		if car.position.x > 8.62:
			break
	_key(KEY_SPACE, true)
	for i in roundi(hz * 0.8):
		await get_tree().physics_frame
		_check(not car.climbing_step(), "Low jump used standing pull-up")
	_key(KEY_SPACE, false)
	_key(KEY_W, false)
	_check(car.position.x > 9.2 and car.position.y > 0.15 and car.is_on_floor(), "Jump blocked by the riser or repeated on hold")
	car.queue_free()

func _jump_short_of_step() -> void:
	# The tread is within probe range, but the front roller never touches it.
	var car := Robot.new()
	car.archetype = "leg_infantry"
	car.gimbal_yaw = -PI * 0.5
	car.position = GameConfig.rm_to_godot(8.80, 7.0, 0.03)
	add_child(car)
	var hz := Engine.physics_ticks_per_second
	for i in roundi(0.3 * hz):
		await get_tree().physics_frame
	_key(KEY_SPACE, true)
	for i in roundi(0.4 * hz):
		await get_tree().physics_frame
		if car._legs.phase == Robot.LegMotion.Phase.FLIGHT:
			break
		if car.leg_lift > 0.80:
			_key(KEY_W, true)
	_key(KEY_SPACE, false)
	_key(KEY_W, false)
	var takeoff_speed := car.velocity.x
	_check(car._legs.step_ahead and takeoff_speed > 0.0 and takeoff_speed < 0.3, "Expected a slow launch near a step")
	var fastest := 0.0
	for i in roundi(0.5 * hz):
		await get_tree().physics_frame
		if car.is_on_floor():
			break
		fastest = maxf(fastest, car.velocity.x)
	_check(absf(fastest - takeoff_speed) < 0.01, "Step probe added forward speed without contact")
	car.queue_free()
