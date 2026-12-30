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
	await _jump_onto_step(8.0, 7.0, 0.0)
	# Vary contact timing. The front rollers meet the wall during extension
	# and the next Space press can coincide with a sliding contact.
	await _jump_onto_step(8.05, 7.29, 10.0)
	await _jump_onto_step(8.05, 7.82, -15.0)
	await _jump_onto_step(8.05, 7.10, 19.0)
	await _jump_short_of_step()
	# Sliding along the seam of the first riser must not knock the nose away.
	await _check_wall_approach(GameConfig.rm_to_godot(8.42, 7.686, 0.03), -20, false, 0.85)
	for angle in [-20, 3, 20, 21]:
		await _check_wall_approach(GameConfig.rm_to_godot(9.52, 7.5, 0.23), angle, false)
	for angle in [-30, 25, 30, 31]:
		await _check_wall_approach(GameConfig.rm_to_godot(8.42, 7.5, 0.03), angle, true)
	for blue in [false, true]:
		await _jump_down_from_highland(blue, true)
		await _jump_down_from_highland(blue, false)
		await _jump_down_from_highland(blue, true, -20.0 if blue else 20.0)
		for from_west in [false, true]:
			await _jump_over_beam(blue, from_west, false)
			await _jump_over_beam(blue, from_west, true)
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
	var heading := car.gimbal_yaw
	for angle in [-21, -20, 20, 21]:
		car.gimbal_yaw = heading + deg_to_rad(angle)
		_check(car._leg_front_ready(Vector3.ZERO) == (abs(angle) <= 20), "Jump yaw limit at %d degrees" % angle)
	car.gimbal_yaw = heading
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

func _jump_onto_step(x: float, y: float, angle: float) -> void:
	var car := Robot.new()
	car.archetype = "leg_infantry"
	car.gimbal_yaw = -PI * 0.5 + deg_to_rad(angle)
	car.position = GameConfig.rm_to_godot(x, y, 0.03)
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
	await get_tree().physics_frame
	_check(car.position.x > 9.2 and car.position.y > 0.15 and car.is_on_floor(), "First step or Space hold failed at %d degrees" % angle)
	_key(KEY_SPACE, true)
	await get_tree().physics_frame
	_key(KEY_SPACE, false)
	for i in roundi(hz * 0.85):
		await get_tree().physics_frame
	_key(KEY_W, false)
	_check(car.position.x > 10.2 and car.position.y > 0.27 and car.is_on_floor(), "Highland curb blocked jump at %d degrees" % angle)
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

func _check_wall_approach(spawn: Vector3, angle: float, stand: bool, approach_time := 0.5) -> void:
	var expected := absf(angle) <= (30.0 if stand else 20.0)
	var car := Robot.new()
	car.archetype = "leg_infantry"
	car.gimbal_yaw = -PI * 0.5 + deg_to_rad(angle)
	car.position = spawn
	add_child(car)
	var hz := Engine.physics_ticks_per_second
	for i in roundi(0.3 * hz):
		await get_tree().physics_frame
	_key(KEY_W, true)
	for i in roundi(approach_time * hz):
		await get_tree().physics_frame
	var label := "%s at %d degrees" % ["Stand" if stand else "Space", angle]
	_check(not car._wall_normals.is_empty() and absf(car.velocity.z) > 0.1, label + " did not start sliding along the wall")
	var start := car.position
	if stand:
		car.toggle_stand()
	else:
		_key(KEY_SPACE, true)
	var started := false
	for i in roundi(0.9 * hz):
		await get_tree().physics_frame
		if i == 0:
			_key(KEY_SPACE, false)
		started = started or (car.climbing_step() if stand else car.jump_cd > 0.0)
	_key(KEY_W, false)
	var crossed := car.is_on_floor() and car.position.x > start.x + 0.30 and car.position.y > start.y + 0.07
	_check(started == expected, label + " trigger mismatch")
	_check(crossed == expected, label + " crossing mismatch")
	car.queue_free()

func _jump_down_from_highland(blue: bool, braced: bool, angle := 0.0) -> void:
	# The 30 cm deck ends in a 5 cm rim with a lower tread behind it.
	var spawn := GameConfig.Field.side(Vector2(11.4, 7.5), blue)
	var dx := 1.0 if blue else -1.0
	var car := Robot.new()
	car.archetype = "leg_infantry"
	car.position = GameConfig.rm_to_godot(spawn.x, spawn.y, 0.335)
	car.gimbal_yaw = -dx * PI * 0.5 + deg_to_rad(angle)
	add_child(car)
	var hz := Engine.physics_ticks_per_second
	for i in roundi(0.33 * hz):
		await get_tree().physics_frame
	_key(KEY_W, true)
	for i in roundi(0.85 * hz):
		await get_tree().physics_frame
		if not braced and (car.position.x - spawn.x) * dx >= 0.72:
			break
	var label := "Highland exit, blue %s, braced %s, angle %d" % [blue, braced, angle]
	var forward := Vector3.FORWARD.rotated(Vector3.UP, car.gimbal_yaw)
	_check(car._braced_against_step(forward) == braced, label + " approach failed")
	var start := car.position.y
	var peak := 0.0
	_key(KEY_SPACE, true)
	for i in roundi(1.6 * hz):
		await get_tree().physics_frame
		if i == 0:
			_key(KEY_SPACE, false)
		peak = maxf(peak, car.position.y - start)
	_key(KEY_W, false)
	_check(peak > 0.22 and peak < 0.255, label + " changed normal clearance")
	_check(car.is_on_floor() and car.position.y < start - 0.25 and (car.position.x - spawn.x) * dx > 2.2,
			label + " did not descend to the lower road")
	car.queue_free()

func _jump_over_beam(blue: bool, from_west: bool, braced: bool) -> void:
	# The double-arrow outer lane has a thin roof 27 cm above a 20 cm road.
	# The wheels can land on the beam, but must roll off onto the opposite road.
	var center := GameConfig.Field.side(Vector2(GameConfig.Field.FAR_X, 0.57), blue)
	var dx := 1.0 if from_west else -1.0
	var car := Robot.new()
	car.archetype = "leg_infantry"
	car.gimbal_yaw = -dx * PI * 0.5
	car.position = GameConfig.rm_to_godot(center.x - dx * 1.43, center.y, 0.23)
	add_child(car)
	var hz := Engine.physics_ticks_per_second
	for i in roundi(0.4 * hz):
		await get_tree().physics_frame
	var label := "Beam at %s, direction %d, braced %s" % [center, dx, braced]
	var forward := Vector3.RIGHT * dx
	_check(car._leg_beam_rise(forward) == 0.0, label + " boosted too far from the mouth")
	if blue:
		car.toggle_stand()
		for i in roundi(0.3 * hz):
			await get_tree().physics_frame
	_key(KEY_W, true)
	for i in roundi(1.15 * hz):
		await get_tree().physics_frame
		if not braced and (center.x - car.position.x) * dx < 0.85:
			break
	_check(car._braced_against_step(forward) == braced, label + " approach failed")
	_check(car._leg_beam_rise(-forward) == 0.0 and car._leg_beam_rise(Vector3.ZERO) == 0.0, label + " boosted without forward drive")
	_check(car._leg_beam_rise(forward.rotated(Vector3.UP, deg_to_rad(21))) == 0.0, label + " boosted across the lane")
	var start := car.position.y
	var peak := 0.0
	_key(KEY_SPACE, true)
	for i in roundi(1.6 * hz):
		await get_tree().physics_frame
		if i == 0:
			_key(KEY_SPACE, false)
		peak = maxf(peak, car.position.y - start)
		if (car.position.x - center.x) * dx > 0.95:
			break
	_key(KEY_W, false)
	_check(peak > 0.32 and peak < 0.37, label + " unexpected clearance " + str(peak))
	_check((car.position.x - center.x) * dx > 0.9 and car.is_on_floor() and absf(car.position.y - start) < 0.03, label + " did not reach the far side")
	_check(car.active_crossing_types.has("vault_tunnel"), label + " missing crossing credit")
	# The same robot must revert to its normal stroke once across.
	for i in roundi(0.5 * hz):
		await get_tree().physics_frame
	start = car.position.y
	peak = 0.0
	_key(KEY_SPACE, true)
	for i in roundi(0.5 * hz):
		await get_tree().physics_frame
		peak = maxf(peak, car.position.y - start)
	_key(KEY_SPACE, false)
	_check(peak > 0.22 and peak < 0.255, label + " normal jump changed on exit")
	car.queue_free()
