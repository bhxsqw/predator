extends Node3D
## Run with --headless res://tests/rune_test.tscn. No network, policy or external client.
const Rune = preload("res://scripts/rune_mechanism.gd")
const Centerpiece = preload("res://scripts/arena_centerpiece.gd")
const Robot = preload("res://scripts/robot_controller.gd")
const Shot = preload("res://scripts/projectile.gd")
const Snapshot = preload("res://scripts/snapshot_codec.gd")
var checks := 0
var failures := 0

func check(ok: bool, label: String) -> void:
	checks += 1
	if not ok:
		failures += 1
		push_error(label)

func _ready() -> void:
	seed(2027)
	MatchRules.set_physics_process(false)
	_test_phases()
	_test_rotation()
	_test_pairs()
	_test_rewards()
	await _test_collisions()
	print("Rune checks: %d, failures: %d" % [checks, failures])
	get_tree().quit(1 if failures else 0)

func _test_phases() -> void:
	var m := Rune.new()
	var s: Dictionary = m.teams.red
	for t in [0, 89, 90, 179, 180, 254, 255, 329, 330, 419]:
		m.advance(t)
		var expected := 1 + int(t >= 90) if t < 180 else 1 + int(t >= 255) + int(t >= 330)
		check(s.chances == expected and m.teams.blue.chances == expected, "Accumulation at %d" % t)
		check(s.targets.is_empty() and m.can_start("red"), "Idle face must stay dark")
	m.reset()
	s = m.teams.red
	m.advance(172.0)
	check(m.start("red", "infantry") and not m.start("red", "another"), "One request per attempt")
	var order := []
	for i in 5:
		check(s.targets.size() == 1 and s.targets[0] not in order, "Small rune repeats a plate")
		order.append(s.targets[0])
		m.hit("red", s.targets[0], 0.12)
		m.advance(172.2 + i * 0.2)
	check(s.buff_type == "small" and s.defense == 0.25 and s.extra_xp == 1200, "Small reward")
	m.advance(180.0)
	check(s.chances == 1 and not m.can_start("red") and m.can_start("blue"), "Small buff crosses phase boundary")
	m.advance(218.0)
	check(m.can_start("red") and s.defense == 0.0 and s.lit_count == 0, "Expired small buff")

func _test_rotation() -> void:
	var m := Rune.new()
	var shaft: Dictionary = m.shaft
	m.advance(181.0)
	check(is_equal_approx(absf(m.travel(3.0)), PI), "Idle large must turn at 10 rpm")
	m.start("red", "infantry")
	var a: float = shaft.a
	var w: float = shaft.w
	check(shaft.t == 0.0 and a >= 0.780 and a <= 1.045 and w >= 1.884 and w <= 2.0, "Curve parameters")
	var start: float = shaft.angle
	var expected: float = start + shaft.sign * ((2.09 - a) * 3.0 + a / w * (1.0 - cos(w * 3.0)))
	for i in 300:
		m.advance(181.0 + (i + 1) * 0.01)
	check(absf(angle_difference(shaft.angle, expected)) < 0.00001, "Integrated angle over 300 ticks")
	m.start("blue", "sentry")
	check(shaft.a == a and shaft.w == w and is_equal_approx(shaft.t, 3.0), "Both faces share one phase")
	m.advance(201.0)
	check(shaft.variable and m.teams.red.targets.is_empty() and m.teams.red.chances == 0, "Separate 20 s attempts")
	m.advance(204.0)
	check(not shaft.variable and is_equal_approx(absf(m.travel(1.0)), PI / 3.0), "Timeout restores uniform motion")
	m.advance(255.0)
	check(m.start("red", "infantry") and shaft.t == 0.0, "New attempt resets the time origin")

func _test_pairs() -> void:
	var m := Rune.new()
	m.advance(180.0)
	m.start("red", "infantry")
	var s: Dictionary = m.teams.red
	check(s.targets.size() == 2 and s.targets[0] != s.targets[1], "Large requires two distinct targets")
	m.advance(182.49)
	var first: int = s.targets.back()
	check(m.hit("red", first, 0.01) and s.targets.size() == 1 and s.hits == 1, "Either target can go first")
	check(not m.hit("red", first, 0.01) and s.hits == 1, "Duplicate hit counted twice")
	m.advance(183.48)
	check(s.targets.size() == 1 and s.lit_count == 0, "Second chance ended too early")
	m.advance(183.50)
	check(s.targets.is_empty() and s.lit_count == 1, "Optional miss and blackout")
	m.advance(183.61)
	check(s.targets.size() == 2 and s.lit_count == 1, "Missing next group")
	for idx in 5:
		if idx not in s.targets:
			check(not m.hit("red", idx, 0.04) and s.lit_count == 0 and s.hits == 0, "Unlit plate must restart progress")
			break
	m.advance(183.72)
	m.hit("red", s.targets[0], 0.05)
	m.hit("red", s.targets[0], 0.05)
	check(s.lit_count == 1 and s.hits == 2, "Both hits count as one group")
	m.advance(186.34)
	check(s.lit_count == 0 and s.hits == 0 and s.operator_until == 200.0, "2.5 s timeout must not extend attempt")
	m.advance(200.0)
	check(not m.can_start("red") and s.targets.is_empty(), "Failed attempt consumed its chance")

func _test_rewards() -> void:
	check(Rune.ring(0.0) == 10 and Rune.ring(0.015) == 10 and Rune.ring(0.016) == 9, "Central rings")
	check(Rune.ring(0.15) == 1 and Rune.ring(0.151) == 0, "Outer radius")
	# [hit count, radius, seconds, attack, defense, cooling]
	for row in [[5,0.14,30,1.5,0.25,1], [6,0.10,35,1.5,0.25,2], [7,0.05,40,1.5,0.25,2],
				[8,0.04,45,2.0,0.25,2], [9,0.02,50,2.0,0.25,3], [10,0.01,60,3.0,0.50,5]]:
		var m := Rune.new()
		var s: Dictionary = m.teams.red
		m.advance(180.0)
		m.start("red", "infantry")
		var now := 180.0
		for group in 5:
			m.hit("red", s.targets[0], row[1])
			if group < row[0] - 5:
				m.hit("red", s.targets[0], row[1])
			else:
				now += 1.0
				m.advance(now)
			if group < 4:
				now += 0.12
				m.advance(now)
		check(s.hits == row[0] and s.buff_remaining_s == row[2] and not m.shaft.variable, "Duration for %d hits" % row[0])
		check(s.attack == row[3] and s.defense == row[4] and s.cooling == row[5], "Rewards for %d hits" % row[0])
		m.advance(255.0)
		m.start("red", "infantry")
		check(not m.hit("red", s.targets[0], 0.106) and m.hit("red", s.targets[0], 0.105), "Second activation minimum ring")
		for i in 5:
			for idx in s.targets.duplicate():
				m.hit("red", idx, 0.05)
			m.advance(255.2 + i * 0.2)
		m.advance(330.0)
		m.start("red", "infantry")
		check(not m.hit("red", s.targets[0], 0.061) and m.hit("red", s.targets[0], 0.060), "Third activation minimum ring")

func _test_collisions() -> void:
	MatchRules.reset_match()
	var rotor := Centerpiece.new().build(self)
	MatchRules.register_rune_mechanism(rotor)
	var shot := Shot.new()
	add_child(shot)
	shot.set_physics_process(false)
	var space := get_world_3d().direct_space_state
	MatchRules.elapsed_s = 180.0
	MatchRules._step_energy_mechanism()
	for team in ["red", "blue"]:
		var r := Robot.new()
		r.team = team
		r.robot_id = team + "_test"
		r.archetype = "tunnel_sentry" if team == "blue" else "leg_infantry"
		add_child(r)
		r.set_physics_process(false)
		MatchRules.register_robot(r)
		r.position = Vector3(2.5, 0, 7.2) if team == "red" else Vector3(24.0, 1.3, 11.0)
		MatchRules.operator_action(r, "rune")
		check(MatchRules.operator_rune_open(team), "Remote request at arbitrary height " + team)
		var s: Dictionary = MatchRules.rune_state[team]
		var blades: Array = rotor.get_meta(team + "_blades")
		shot.shooter_id = r.robot_id
		r.position += Vector3(1.0, 0.6, 1.0)
		MatchRules.elapsed_s += 0.3
		MatchRules._step_energy_mechanism()
		await get_tree().physics_frame
		var plate: Area3D = blades[s.targets[0]].area
		var pos := plate.global_position
		var n := plate.global_basis.z.normalized()
		check(pos.is_equal_approx(MatchRules.get_active_rune_target(team).pos), "Aim and plate are misaligned")
		shot.team = "blue" if team == "red" else "red"
		shot._validate_and_score_armor(plate, pos, -n * 25)
		shot.team = team
		shot._validate_and_score_armor(plate, pos, n * 25)
		shot._validate_and_score_armor(plate, pos, -n * 11.99)
		shot._validate_and_score_armor(plate, plate.to_global(Vector3(0.12, 0.12, 0)), -n * 25)
		check(s.hits == 0, "Wrong side, rear, slow or outside disk")
		var hit := shot._check_segment_hit(space, pos + n * 0.08, pos - n * 0.08, -n * 22.0)
		check(hit and s.hits == 1 and s.ring_total == 10, "Physical front impact " + team)
	var data := MatchRules.serialize_match_state()
	var restored := Snapshot.decode(Snapshot.encode([], data))
	MatchRules.reset_match()
	MatchRules.apply_network_match_state(restored[1])
	check(MatchRules.rune_state == data.runes and MatchRules.rune.shaft == data.rune_shaft, "Network state and shaft phase")
	check(absf(angle_difference(rotor.rotation.z, data.rune_shaft.angle)) < 0.00001, "Snapshot rotor transform")
	await _test_shots(MatchRules.robots.red_test)
	MatchRules.clear_robots()

func _test_shots(r: Robot) -> void:
	# Exercise the real gimbal, 17 mm ballistic substeps and moving sensors.
	# Only the trigger timing is scripted. There is no direct hit injection here.
	seed(339)
	MatchRules.reset_match()
	MatchRules.elapsed_s = 180.0
	MatchRules._step_energy_mechanism()
	MatchRules.operator_action(r, "rune")
	var s: Dictionary = MatchRules.rune_state.red
	r.position = Vector3(9.8, 0.08, 3.25)
	r.gimbal_yaw = -2.36
	r._sync_gimbal_rotation()
	r.ammo = 20
	r.set_rune_mode(true)
	var last := -100
	for i in 1000:
		await get_tree().physics_frame
		MatchRules.elapsed_s = 180.0 + i * 0.01
		MatchRules._step_energy_mechanism()
		if s.buff_type == "large":
			break
		r.fire_cd = maxf(0.0, r.fire_cd - 0.01)
		if r._step_player_builtin_autoaim(0.01) and r._player_rune_aim_active and i >= last + 60:
			if r.try_fire(0.0):
				last = i
	check(s.lit_count == 5 and s.buff_type == "large", "Live 17 mm shots did not activate the rotating rune")
	check(r.xp == 750 + (20 - r.ammo), "Large XP must go to living infantry")
	check(MatchRules.rune_state.blue.buff_type == "", "Buff leaked to other team")
	MatchRules.reset_match()
	MatchRules.operator_action(r, "rune")
	for i in 5:
		MatchRules.rune.hit("red", MatchRules.rune_state.red.targets.front(), 0.02)
		MatchRules.elapsed_s += 0.2
		MatchRules._step_energy_mechanism()
	# Unlock enough levels to test the rune pool independently of the level cap.
	MatchRules.team_state.red.tech_core_level = 3
	var before := r.xp
	r.grant_xp(700.0)
	r.grant_xp(700.0)
	check(r.xp == before + 2600.0, "Small bonus must be capped at 1200 extra XP")
	var hp := MatchRules.get_base_hp("red")
	MatchRules.territories.red_outpost.temporary = true
	MatchRules.team_state.red.base_armor_open = true
	MatchRules.apply_armor_hit("red_base", "red", "base", 0, 20, "blue_test")
	check(MatchRules.get_base_hp("red") == hp - 15, "Small rune must protect the base")
