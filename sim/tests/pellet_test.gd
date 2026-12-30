extends "res://scripts/main.gd"
## Run headless for scoring and terrain checks. With a GPU, append
## -- --bench for frame times in the same arena at different round counts.

const Pellets = preload("res://scripts/pellet_field.gd")
const Ballistics = preload("res://scripts/pellet_physics.gd")
const Shot = preload("res://scripts/projectile.gd")
var failures := 0
var hits := 0
var gpu := DisplayServer.get_name() != "headless"

func _capture_mouse_deferred() -> void:
	mouse_locked_in_match = false

func check(ok: bool, label: String) -> void:
	if not ok:
		push_error(label)
		failures += 1

func _ready() -> void:
	AppSettings.enable_auto_aim = false
	AppSettings.enable_rl_bridge = false
	super()
	menu.operator_tab.button_pressed = true
	_on_start_singleplayer()
	set_process_input(false)
	set_physics_process(false)
	MatchRules.set_physics_process(false)
	MatchRules.hit_event.connect(func(_target, _attacker, _damage, _type): hits += 1)
	for car in MatchRules.get_all_robots():
		car.set_process(false)
		car.set_physics_process(false)
		car.hp_label_3d.visible = false
	hud_node.hide()
	ob_camera.make_current()
	var target: Node3D = MatchRules.robots.blue_leg_1
	target.position = Vector3(4.2, 0, 7.5)
	target.chassis_visual.rotation = Vector3(0, PI, 0)
	target.gimbal_yaw = PI
	target._sync_gimbal_rotation()
	target._record_chassis_visual_pose(0.01)
	var plate: Area3D = target.armor_plates[0]
	await get_tree().physics_frame
	await get_tree().physics_frame
	check(is_equal_approx(Ballistics.DIAMETER_M, 0.0168) and is_equal_approx(Ballistics.MASS_KG, 0.0032), "TPU round dimensions")
	_check_flight()
	_check_contacts()
	var start := plate.global_position + Vector3.BACK * 0.8
	controlled_robot.spawn_projectile(start, Vector3.FORWARD * 25.0, true)
	for tick in 7:
		await get_tree().physics_frame
	check(hits == 1 and is_equal_approx(target.max_hp - target.hp, 20.0), "One live armor hit")
	var field := robots_root.get_node_or_null("SpentPellets") as Pellets
	if not gpu:
		check(not field, "Dedicated server created visual debris")
		field = Pellets.new()
		robots_root.add_child(field)
		field.impact(plate.global_position, plate.global_basis.z, Vector3.FORWARD * 25.0, true)
	if not field or field._moving.size() != 1:
		push_error("Missing armor rebound")
		get_tree().quit(1)
		return
	var rebound := field._moving[0].velocity
	print("Tilted armor rebound %.3f m/s, %.3f J" % [rebound.length(), 0.5 * Ballistics.MASS_KG * rebound.length_squared()])
	check(rebound.dot(plate.global_basis.z) > 0.0 and rebound.y > 0.0 and rebound.length() < 25, "Oblique armor rebound")
	controlled_robot.spawn_projectile(start, Vector3.FORWARD * 25.0, false)
	for tick in 7:
		await get_tree().physics_frame
	check(hits == 1, "Visual copy scored damage")
	if gpu:
		check(field._moving.size() == 2 and field._air.visible_instance_count == 2, "Immediate local and remote visuals")
	_advance(field)
	check(hits == 1 and field.settled_count == (2 if gpu else 1), "Rest without secondary scoring")
	var first_page := field._page
	if gpu:
		if not first_page:
			get_tree().quit(1)
			return
		check(first_page.visible_instance_count == 2 and first_page.instance_count == 64, "First few pellets visible")
		for batch in field.get_children():
			check(batch.layers == 2, "Debris in the aim camera")
	# Continuous PVC, a raised deck and the ground inside a low tunnel.
	for pt in [Vector3(4.2, 6.5, 0), Vector3(6, 12, 0.2), Vector3(14.926, 1.54, 0)]:
		var ground := GameConfig.rm_to_godot(pt.x, pt.y, pt.z)
		var before := field.settled_count
		field.impact(ground, Vector3.UP, Vector3.DOWN, false)
		_advance(field)
		check(field.settled_count == before + 1, "Lost a ball on " + str(pt))
		if gpu:
			var pos := field._page.get_instance_transform(field._page.visible_instance_count - 1).origin
			check(absf(pos.y - ground.y - Pellets.RADIUS_M) < 0.003, "Wrong surface at " + str(pos))
	var count := field.settled_count
	for i in 128:
		field.impact(Vector3(4.15, 0, 7.5), Vector3.UP, Vector3(0.8, -2.8, 0.4), false)
	_advance(field)
	check(field.settled_count == count + 128, "Lost rounds across batch growth")
	check(field.find_children("*", "CollisionObject3D", true, false).is_empty(), "Debris must have no colliders")
	check(not field.is_physics_processing(), "Resting rounds kept physics running")
	if gpu:
		check(first_page.visible_instance_count == 64, "Full page was overwritten")
		check(field._rolling_shadows.visible_instance_count == 0, "Orphaned rolling shadows")
		check(field._page.visible_instance_count == field.settled_count - 64, "Incorrect second page")
	if OS.get_cmdline_user_args().has("--bench"):
		_stress_test()
		if gpu:
			await _benchmark()
	_restart_current_match()
	await get_tree().process_frame
	await get_tree().process_frame
	check(not is_instance_valid(field), "Old match pellets survived a restart")
	print("Pellet test failures=", failures)
	get_tree().quit(1 if failures else 0)

func _check_flight() -> void:
	# Fire above the arena so the horizontal shot can drop freely. Sample
	# the actual projectile, independently of the gimbal's approximation.
	for distance in [5.0, 10.0, 15.0]:
		for aimed in [false, true]:
			var shot := Shot.new()
			shot.position = Vector3.UP * 12.0
			var pitch := Ballistics.aim_pitch(distance, 0.0, 25.0) if aimed else 0.0
			shot.velocity = Vector3.RIGHT.rotated(Vector3.BACK, pitch) * 25.0
			robots_root.add_child(shot)
			var elapsed := 0.0
			var energy := 0.5 * 25.0 * 25.0
			while shot.position.x < distance and elapsed < 1.0:
				var dt := minf(0.01, (distance - shot.position.x) / shot.velocity.x)
				if dt < 0.000001:
					break
				shot._physics_process(dt)
				elapsed += dt
				var next_energy := 0.5 * shot.velocity.length_squared() + Ballistics.GRAVITY * (shot.position.y - 12.0)
				check(next_energy <= energy + 0.0001, "Aerodynamic drag added energy")
				energy = next_energy
			var drop := 12.0 - shot.position.y
			check(absf(shot.position.x - distance) < 0.001, "Missed range sample")
			if aimed:
				check(absf(drop) < 0.025, "Incorrect gimbal compensation at %.1f m: %.4f" % [distance, drop])
			else:
				print("Horizontal %.0f m: %.4f s, %.3f m/s, drop %.4f m" % [distance, elapsed, shot.velocity.length(), drop])
				check(elapsed > distance / 25.0 and shot.velocity.x < 25.0, "Missing air resistance")
				check(absf(elapsed - Ballistics.flight_time(distance, 25.0)) < 0.003, "Flight time mismatch")
				check(drop > 0.5 * Ballistics.GRAVITY * pow(distance / 25.0, 2), "Insufficient drop")
			shot.free()

func _check_contacts() -> void:
	var field := Pellets.new()
	robots_root.add_child(field)
	var p := Pellets.Pellet.new()
	for armor in [true, false]:
		for speed in [0.05, 1.0, 9.0, 25.0, 30.0]:
			for angle in range(0, 90, 2):
				p.velocity = Vector3.DOWN.rotated(Vector3.RIGHT, deg_to_rad(angle)) * speed
				field._bounce(p, Vector3.ZERO, Vector3.UP, armor)
				check(p.velocity.y >= 0.0 and p.velocity.length() < speed, "Impact added energy or went through the surface")
				if angle == 88:
					check(p.velocity.length() > speed * 0.90, "Grazing shot lost too much tangential speed")
	# Free flight after an impact must dissipate mechanical energy too.
	var space := get_world_3d().direct_space_state
	p.pos = Vector3(4, 12, 7)
	p.support = Vector3.ZERO
	p.velocity = Vector3.RIGHT * 9.0
	for i in 25:
		field._step(p, space)
	check(p.velocity.x < 8.5 and p.pos.y < 11.0, "No drag or gravity on rebound")
	# Drop from one metre, then measure free rolling on the PVC. A ball
	# on a 23-degree ramp must start rolling even from rest.
	var ground := GameConfig.rm_to_godot(4.2, 6.5)
	p.pos = ground + Vector3.UP * (1.0 + Pellets.RADIUS_M)
	p.velocity = Vector3.ZERO
	var bounces := 0
	var height := 0.0
	for step in 150:
		var before := p.velocity.y
		if not field._step(p, space):
			break
		if before < 0.0 and p.velocity.y > 0.25:
			bounces += 1
		if bounces == 1:
			height = maxf(height, p.pos.y - ground.y - Pellets.RADIUS_M)
	check(bounces == 2 and height > 0.13 and height < 0.17, "Wrong rebound height or repeated ground chatter")
	field._bounce(p, ground, Vector3.UP, false)
	p.velocity = Vector3.RIGHT
	for step in 150:
		if not field._step(p, space):
			break
	print("Drop 1 m: rebound %.3f m, roll from 1 m/s: %.3f m" % [height, p.pos.distance_to(ground)])
	check(field.settled_count == 2 and p.pos.distance_to(ground) < 0.65, "Rolling resistance failed")
	var ramp := GameConfig.rm_to_godot(5.0, 10.869 - 0.1 / tan(deg_to_rad(23.0)), 0.1)
	var slope := space.intersect_ray(PhysicsRayQueryParameters3D.create(ramp + Vector3.UP * 0.05, ramp + Vector3.DOWN * 0.05, 1))
	check(not slope.is_empty(), "Missing ramp")
	if not slope.is_empty():
		field.impact(slope.position, slope.normal, -slope.normal * 0.1, false)
		_advance(field)
		check(field.settled_count == 3, "Ramp ball did not settle")
		if gpu:
			check(field._page.get_instance_transform(2).origin.y < ramp.y - 0.05, "Stopped on steep ramp")
	field.free()

func _advance(field: Pellets) -> void:
	for step in 400:
		if field._moving.is_empty():
			return
		field._physics_process(Pellets.STEP)
	check(false, "Rounds did not settle within eight seconds")

func _stress_test() -> void:
	# Mix low grazing shots with rebounds across the real field, including
	# the wall seams, narrow grooves and both sides of the PVC crown.
	var field := Pellets.new()
	robots_root.add_child(field)
	var rng := RandomNumberGenerator.new()
	rng.seed = 1632
	var space := get_world_3d().direct_space_state
	var q := PhysicsRayQueryParameters3D.new()
	q.collision_mask = 1
	for i in 1000:
		q.from = Vector3(rng.randf_range(0.5, 27.5), 3.0, rng.randf_range(0.3, 14.7))
		q.to = q.from + Vector3.DOWN * 4.0
		var hit := space.intersect_ray(q)
		if hit.is_empty():
			continue
		var dir := Vector3(0, -rng.randf(), 1).normalized().rotated(Vector3.UP, rng.randf_range(0, TAU))
		if i % 2 == 0:
			field.impact(hit.position, hit.normal, dir * rng.randf_range(3, 25), false)
		else:
			var n := Vector3.BACK.rotated(Vector3.RIGHT, deg_to_rad(-15)).rotated(Vector3.UP, rng.randf_range(0, TAU))
			var incoming := -n.rotated(Vector3.UP, rng.randf_range(-0.55, 0.55)) * rng.randf_range(18, 25)
			field.impact(hit.position + Vector3.UP * 0.25, n, incoming, true)
	_advance(field)
	print("Mixed impacts: %d settled, %d moving" % [field.settled_count, field._moving.size()])
	check(field.settled_count == 1000 and not field.is_physics_processing(), "Lost or stuck at a terrain seam")
	field.free()

func _benchmark() -> void:
	var field := Pellets.new()
	robots_root.add_child(field)
	robots_root.get_node("SpentPellets").hide()
	ob_camera.look_at_from_position(Vector3(5.2, 0.57, 9.8), Vector3(4.2, 0.15, 7.5))
	var rng := RandomNumberGenerator.new()
	rng.seed = 7168
	for count in [0, 64, 500, 5000]:
		while field.settled_count < count:
			var ground := GameConfig.rm_to_godot(rng.randf_range(3.5, 5.4), rng.randf_range(5.9, 7.4))
			field._settle(ground + Vector3.UP * Pellets.RADIUS_M, Vector3.UP)
		for i in 90:
			await RenderingServer.frame_post_draw
		var times := PackedInt64Array()
		var last := Time.get_ticks_usec()
		for i in 400:
			await RenderingServer.frame_post_draw
			var now := Time.get_ticks_usec()
			times.append(now - last)
			last = now
		times.sort()
		print("Resting %d: median %.3f ms, p95 %.3f ms, draws %d" % [
			count, times[200] / 1000.0, times[379] / 1000.0,
			Performance.get_monitor(Performance.RENDER_TOTAL_DRAW_CALLS_IN_FRAME)])
	field.free()
	# Isolate the extra cost after impact. Warm up at the configured fire
	# interval, then sample two seconds with one or six continuous streams.
	for guns in [1, 6]:
		field = Pellets.new()
		robots_root.add_child(field)
		var samples := PackedInt64Array()
		var start := Time.get_ticks_usec()
		var next_volley := start
		var last := start
		var peak := 0
		while last - start < 5000000:
			if last >= next_volley:
				next_volley += 50000
				for gun in guns:
					var angle: float = (float(gun) - (guns - 1) * 0.5) * 0.17
					var n := Vector3.BACK.rotated(Vector3.RIGHT, deg_to_rad(-15)).rotated(Vector3.UP, angle)
					field.impact(Vector3(4.2, 0.25, 7.75), n, Vector3.FORWARD * 23.0, true)
			peak = maxi(peak, field._moving.size())
			await RenderingServer.frame_post_draw
			var now := Time.get_ticks_usec()
			if now - start > 3000000:
				samples.append(now - last)
			last = now
		samples.sort()
		print("Rebounds %d/s: peak %d in motion, median %.3f ms, p95 %.3f ms" % [
			guns * 20, peak, samples[samples.size() / 2] / 1000.0, samples[int(samples.size() * 0.95)] / 1000.0])
		field.free()
