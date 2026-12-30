extends Node3D
## Hold real drive input against the arena mesh. Even one degree off normal
## used to alternate between motor thrust and depenetration every other tick.
const Robot = preload("res://scripts/robot_controller.gd")
const Terrain = preload("res://scripts/arena_terrain.gd")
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

func _spawn(arch: String, x: float, y: float, heading: float) -> Robot:
	var car := Robot.new()
	car.robot_id = arch + "_" + str(heading)
	car.archetype = arch
	car.position = GameConfig.rm_to_godot(x, y, 0.03)
	car.gimbal_yaw = deg_to_rad(heading)
	add_child(car)
	car.collision_mask &= ~2 # Run overlapping routes without car-to-car hits.
	return car

func _ready() -> void:
	MatchRules.set_physics_process(false)
	Terrain.new().build(self)
	var cars: Array[Robot] = []
	var corners: Array[Robot] = []
	var diagonal: Array[Robot] = []
	for arch in GameConfig.ARCHETYPES:
		for heading in [65, 89, 90, 91]:
			cars.append(_spawn(arch, 0.85, 5.0, heading))
		diagonal.append(_spawn(arch, 0.85, 5.0, 134))
		corners.append(_spawn(arch, 1.74, 1.0, 135))
		corners.append(_spawn(arch, 0.85, 5.0, 112.5))
	var jumper := _spawn("leg_infantry", 8.3, 7.0, -90)
	for i in 24:
		await get_tree().physics_frame
	_key(KEY_W, true)
	var hz := Engine.physics_ticks_per_second
	for i in hz:
		await get_tree().physics_frame
	var starts := {}
	for car in cars + corners + diagonal:
		starts[car] = car.position
	var diagonal_normal := Vector3(1, 0, -1).normalized()
	var peak_x := 0.0
	var peak_diagonal := 0.0
	var peak_y := 0.0
	var peak_speed := 0.0
	var corner_drift := 0.0
	jumper._jump_buffer_timer = 0.12
	for i in hz:
		await get_tree().physics_frame
		for car in cars:
			peak_x = maxf(peak_x, absf(car.position.x - starts[car].x))
			peak_y = maxf(peak_y, absf(car.get_position_delta().y))
			peak_speed = maxf(peak_speed, absf(car.velocity.x))
		for car in corners:
			corner_drift = maxf(corner_drift, car.position.distance_to(starts[car]))
		for car in diagonal:
			var offset: Vector3 = car.position - starts[car]
			peak_diagonal = maxf(peak_diagonal, absf(offset.dot(diagonal_normal)))
	_key(KEY_W, false)
	print("Wall variation (mm): %.3f horizontal, %.3f vertical/tick, %.3f corner, %.3f diagonal" %
			[peak_x * 1000, peak_y * 1000, corner_drift * 1000, peak_diagonal * 1000])
	_check(peak_x < 0.0005 and peak_speed < 0.005, "Wall-normal oscillation")
	_check(peak_y < 0.002, "Floor snap bounced during wall slide")
	_check(corner_drift < 0.0005, "Corner oscillation")
	_check(peak_diagonal < 0.0005, "Diagonal wall oscillation on crossfall")
	for car in diagonal:
		_check(starts[car].x - car.position.x > 0.015, "Lost diagonal slide " + car.robot_id)
	for car in cars:
		var gap := car.position.x - car.chassis_half_size.x
		_check(gap >= 0 and gap < 0.02, "Wall clearance " + car.robot_id)
		var expected := -cos(car.gimbal_yaw) * car._effective_speed()
		_check(absf(car.position.z - starts[car].z - expected) < 0.02, "Lost wall slide " + car.robot_id)
	_check(jumper.position.x > 9.2 and jumper.is_on_floor(), "Could not jump onto 200 mm step")
	for car in cars + corners + diagonal:
		starts[car] = car.position
	_key(KEY_S, true)
	await get_tree().physics_frame
	_key(KEY_S, false)
	for car in cars + corners + diagonal:
		_check(car.position.x > starts[car].x + 0.0005, "Stuck in reverse " + car.robot_id)
	print("Wall collision checks complete, failures=", failures)
	get_tree().quit(1 if failures else 0)
