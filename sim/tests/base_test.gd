extends Node3D
## Exercise the actual aiming code, moving cover and projectile queries on both teams.
const Targets = preload("res://scripts/arena_targets.gd")
const Terrain = preload("res://scripts/arena_terrain.gd")
const Robot = preload("res://scripts/robot_controller.gd")
const Shot = preload("res://scripts/projectile.gd")
var failed := 0
var checks := 0

func check(ok: bool, label: String) -> void:
	checks += 1
	if not ok:
		push_error(label)
		failed += 1

# With a GPU, sample the simulator's own 640x480 aiming camera at the two
# projected LED centres. This catches wrong team colours and hidden CAD bars.
func check_camera(robot: Node, plate: Area3D, team: String, label: String) -> void:
	var camera: Camera3D = robot.aim_camera
	camera.global_transform = robot.aim_cam_anchor.global_transform
	await RenderingServer.frame_post_draw
	var img: Image = robot.get_aim_camera_image()
	check(img != null and not img.is_empty(), label + " aiming camera")
	if img == null or img.is_empty():
		return
	for offset in [-0.063, 0.063]:
		var px := Vector2i(camera.unproject_position(plate.to_global(Vector3(offset,0,0))))
		var pixels := 0
		for y in range(-6, 7):
			for x in range(-2, 3):
				var p := px + Vector2i(x,y)
				if not Rect2i(Vector2i.ZERO, img.get_size()).has_point(p):
					continue
				var c := img.get_pixelv(p)
				var primary := c.r if team == "red" else c.b
				var other := c.b if team == "red" else c.r
				if primary > 0.7 and primary > other * 1.9:
					pixels += 1
		check(pixels >= 12, "%s light guide %.3f, pixels %d" % [label, offset, pixels])
	await get_tree().physics_frame

func point_camera(robot: Node, start: Vector3, target: Vector3) -> void:
	var dir := start.direction_to(target)
	# Turn around the actual camera position on successive lock attempts.
	robot.gimbal_yaw_node.global_position = start
	robot.gimbal_yaw = atan2(-dir.x, -dir.z)
	robot.gimbal_pitch = asin(dir.y)
	robot.gimbal_yaw_rate = 0.0
	robot.gimbal_pitch_rate = 0.0
	robot._sync_gimbal_rotation()
	robot.gimbal_pitch_node.global_position = start
	robot.aim_cam_anchor.global_position = start
	robot.muzzle_node.global_position = start

func check_reticle_order(robot: Robot, eye: Vector3, post: Dictionary, base: Dictionary, team: String) -> void:
	# Two cars in the same cone. Keep the first lock and change only the
	# reticle, including a farther protected car and both kinds of structure.
	var cars := []
	var direction := eye.direction_to(post.rotor.global_position)
	var side := direction.cross(Vector3.UP).normalized()
	for i in 2:
		var car := Robot.new()
		car.team = team
		car.robot_id = "target_%d" % i
		car.position = eye + direction * (2.0 + 2.5 * i) + side * (0.51 - 0.75 * i)
		car.gimbal_yaw = atan2(direction.x, direction.z)
		add_child(car)
		car.set_physics_process(false)
		MatchRules.register_robot(car)
		cars.append(car)
	cars[1].invuln_timer = 5.0
	for i in [0, 1, 0, 1]:
		point_camera(robot, eye, cars[i].armor_plates[0].global_position)
		robot._step_player_builtin_autoaim(0.01)
		check(robot._player_locked_target_id == cars[i].robot_id, team+" centred car %d" % i)
	point_camera(robot, eye, post.rotor.global_position)
	robot._step_player_builtin_autoaim(0.01)
	check(robot._player_locked_target_id == "outpost:"+team, team+" post before cars")
	point_camera(robot, eye, base.plates[0].global_position)
	robot._step_player_builtin_autoaim(0.01)
	check(robot._player_locked_target_id == "base:"+team, team+" base before cars")
	robot.set_rune_mode(true)
	robot._step_player_builtin_autoaim(0.01)
	check(robot._player_locked_target_id.is_empty(), team+" no cross-mode fallback")
	robot.set_rune_mode(false)
	for car in cars:
		MatchRules.unregister_robot(car.robot_id)
		car.queue_free()

func _ready() -> void:
	# Include the actual pedestal and sloped field in sight and damage queries.
	Terrain.new().build(self)
	var robot := Robot.new()
	robot.robot_id = "plate_tester"
	add_child(robot)
	robot.set_physics_process(false)
	var render := DisplayServer.get_name() != "headless"
	if render:
		robot.ensure_aim_viewport()
		robot.enable_aim_camera(true)
	var shot := Shot.new()
	add_child(shot)
	shot.set_physics_process(false)
	var space := get_world_3d().direct_space_state
	for team in ["red", "blue"]:
		var state: Dictionary = MatchRules.team_state[team]
		state.outpost_hp = 1000.0
		state.base_armor_open = false
		state.base_armor_temp_open_s = 0.0
		robot.team = "red" if team == "blue" else "blue"
		shot.team = robot.team
		var info := Targets.build_base(self, team, render)
		MatchRules.bases[team] = info
		var post := Targets.build_outpost(self, team, render)
		MatchRules.outposts[team] = post
		check(post.plates.size() == 3, team + " outpost count")
		for i in 3:
			var p: Area3D = post.plates[i]
			check(absf(p.position.y - (i-1)*0.102) < 0.0001, team + " outpost plate height")
			check(p.get_meta("team") == team and p.collision_layer == 4, team + " outpost plate team")
		check(info.plates.size() == 3 and info.petals.size() == 3, team + " count")
		check(info.root.global_basis.z.dot(Vector3.RIGHT if team == "red" else Vector3.LEFT) > 0.999, team + " forward")
		for stage in ["closed", "dart", "expired", "permanent", "destroyed"]:
			MatchRules.territories[team + "_outpost"].temporary = stage == "dart"
			state.base_armor_temp_open_s = 12.0 if stage == "dart" else 0.0
			state.base_armor_open = stage in ["permanent", "destroyed"]
			if stage == "permanent":
				state.outpost_hp = 0.0
			if stage == "destroyed":
				state.base_hp = 0.0
			MatchRules.elapsed_s += 0.1
			var live: bool = stage in ["dart", "permanent"]
			Targets.update_base(info, team, 0.15)
			if stage in ["dart", "expired", "permanent"]:
				check(info.travel > 0.0 and info.travel < 1.0, team + " shield interpolation")
			Targets.update_base(info, team, 0.40)
			await get_tree().physics_frame
			await get_tree().physics_frame
			for plate: Area3D in info.plates:
				var label := "%s %s %s" % [team,stage,plate.name]
				var normal := plate.global_basis.z
				var pt := plate.global_position
				var start := pt + normal * 1.6
				start.y = 0.30 # Ground robot sight line, below the armor centre.
				var dir := start.direction_to(pt)
				var end := pt + dir * 0.03
				check(absf(pt.y-0.5612155) < 0.0001, label+" height")
				check(plate.visible == live and plate.collision_layer == (4 if live else 0),label+" state")
				var ray := PhysicsRayQueryParameters3D.create(start,end,4)
				ray.collide_with_areas = true
				var hit := space.intersect_ray(ray)
				check(hit.get("collider") == plate if live else hit.is_empty(),label+" layer 4")
				point_camera(robot, start, pt)
				if render and stage == "dart":
					await check_camera(robot, plate, team, label)
				robot._step_player_builtin_autoaim(0.01)
				check((robot._player_locked_target_id == "base:"+team) == (stage != "destroyed"),label+" player lock independent of shield")
				check(robot._visible_base_plate(team,start) == (plate if live else null),label+" AI lock")
				var before := float(state.base_hp)
				shot._check_segment_hit(space,start,end,dir * 25.0)
				check((float(state.base_hp) < before) == live,label+" projectile")
				check(not shot._validate_and_score_armor(plate,pt,normal),label+" back face")
				if stage == "permanent":
					var wall := StaticBody3D.new()
					var cs := CollisionShape3D.new()
					cs.shape = BoxShape3D.new()
					cs.shape.size = Vector3.ONE * 0.24
					wall.position = pt.lerp(start, 0.5)
					wall.add_child(cs)
					add_child(wall)
					await get_tree().physics_frame
					before = float(state.base_hp)
					shot._check_segment_hit(space,start,end,dir * 25.0)
					check(before == state.base_hp,label+" cover blocks damage")
					check(robot._visible_base_plate(team,start) == null,label+" cover blocks AI")
					robot._step_player_builtin_autoaim(0.01)
					check(robot._player_locked_target_id == "base:"+team,label+" cover does not block reticle selection")
					wall.free()
			if stage == "dart":
				# From the deck the exposed base and the live outpost share the aiming cone.
				var eye := Vector3(15.0,0.52,11.75) if team == "red" else Vector3(13.0,0.52,3.25)
				point_camera(robot, eye, post.rotor.global_position)
				robot._step_player_builtin_autoaim(0.01)
				check(robot._player_locked_target_id == "outpost:"+team, team+" post centred")
				point_camera(robot, eye, info.plates[0].global_position)
				robot._step_player_builtin_autoaim(0.01)
				check(robot._player_locked_target_id == "base:"+team, team+" base centred")
				check_reticle_order(robot, eye, post, info, team)
	print("Base checks: %d, failures: %d" % [checks, failed])
	get_tree().quit(1 if failed else 0)
