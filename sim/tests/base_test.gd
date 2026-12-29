extends Node3D
## Exercise the actual aiming code, moving cover and projectile queries on both teams.
const Targets = preload("res://scripts/arena_targets.gd")
const Robot = preload("res://scripts/robot_controller.gd")
const Shot = preload("res://scripts/projectile.gd")
var failed := 0
var checks := 0

func check(ok: bool, label: String) -> void:
	checks += 1
	if not ok:
		push_error(label)
		failed += 1

func _ready() -> void:
	var robot := Robot.new()
	robot.robot_id = "plate_tester"
	add_child(robot)
	robot.set_physics_process(false)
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
		var info := Targets.build_base(self, team, false)
		MatchRules.bases[team] = info
		check(info.plates.size() == 3 and info.petals.size() == 3, team + " count")
		check(info.root.global_basis.z.dot(Vector3.RIGHT if team == "red" else Vector3.LEFT) > 0.999, team + " forward")
		for stage in ["closed", "dart", "expired", "permanent", "destroyed"]:
			state.base_armor_temp_open_s = 12.0 if stage == "dart" else 0.0
			state.base_armor_open = stage in ["permanent", "destroyed"]
			if stage == "permanent":
				state.outpost_hp = 0.0
			if stage == "destroyed":
				state.base_hp = 0.0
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
				var start := pt + normal * 1.2
				var end := pt - normal * 0.03
				check(absf(pt.y-0.5612155) < 0.0001, label+" height")
				check(plate.visible == live and plate.collision_layer == (4 if live else 0),label+" state")
				var ray := PhysicsRayQueryParameters3D.create(start,end,4)
				ray.collide_with_areas = true
				var hit := space.intersect_ray(ray)
				check(hit.get("collider") == plate if live else hit.is_empty(),label+" layer 4")
				robot.muzzle_node.global_position = start
				robot.gimbal_pitch_node.global_position = start
				robot.gimbal_pitch_node.look_at(pt)
				robot.aim_cam_anchor.global_position = start
				robot.muzzle_node.global_position = start
				robot._step_player_builtin_autoaim(0.01)
				check((robot._player_locked_target_id == "base:"+team) == live,label+" player lock")
				check(robot._visible_base_plate(team,start) == (plate if live else null),label+" AI lock")
				var before := float(state.base_hp)
				shot._check_segment_hit(space,start,end,-normal)
				check((float(state.base_hp) < before) == live,label+" projectile")
				check(not shot._validate_and_score_armor(plate,pt,normal),label+" back face")
				if stage == "permanent":
					var wall := StaticBody3D.new()
					var cs := CollisionShape3D.new()
					cs.shape = BoxShape3D.new()
					cs.shape.size = Vector3.ONE * 0.24
					wall.position = pt + normal * 0.7
					wall.add_child(cs)
					add_child(wall)
					await get_tree().physics_frame
					before = float(state.base_hp)
					shot._check_segment_hit(space,start,end,-normal)
					check(before == state.base_hp,label+" cover blocks damage")
					check(robot._visible_base_plate(team,start) == null,label+" cover blocks AI")
					wall.free()
	print("Base checks: %d, failures: %d" % [checks, failed])
	get_tree().quit(1 if failed else 0)
