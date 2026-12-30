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
	_check(car.velocity.y > 0.0 and car.velocity.y < 0.6 * car.spec.jump_velocity, "Missing powered push")
	if air_key != KEY_NONE:
		_key(air_key, true)
	var peak := 0.0
	var flight := 0.0
	for i in roundi(0.5 * hz):
		var incoming := car.velocity
		await get_tree().physics_frame
		peak = maxf(peak, car.position.y - start.y)
		if not car.is_on_floor():
			continue
		flight = (i + 2.0) / hz
		_check(incoming.y < -4.4, "Descent too slow")
		_check(car.velocity.x > 0.80 * incoming.x and car.velocity.x < 0.92 * incoming.x, "Unexpected speed loss at landing")
		match air_key:
			KEY_NONE:
				_check(incoming.x > 0.95 * speed, "Releasing W braked in midair")
			KEY_S:
				_check(incoming.x > 0.68 * speed and incoming.x < 0.9 * speed, "Reverse lost launch momentum or had no effect")
			KEY_D:
				_check(incoming.x > 0.8 * speed and incoming.z > 0.1 and incoming.z < 0.45, "Air steering outside correction range")
		break
	if air_key != KEY_NONE:
		_key(air_key, false)
	_check(peak > 0.29 and peak < 0.33, "Jump clearance changed")
	_check(flight >= 0.27 and flight <= 0.31, "Unexpected flight time")
	var key_name := "coast" if air_key == KEY_NONE else OS.get_keycode_string(air_key)
	print("%s, apex %.3f m, flight %.3f s, landing %.2f m/s" % [key_name, peak, flight, car.velocity.x])
	for i in roundi(0.20 * hz):
		await get_tree().physics_frame
		_check(car.is_on_floor() and car.leg_lift == 0.0 and car.stand_lift == 0.0, "Legs bounced after impact")
	_check(car.velocity.length() < 0.01, "Chassis kept sliding after braking")
	car.queue_free()
