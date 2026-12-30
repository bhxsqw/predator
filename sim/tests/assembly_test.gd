extends Node3D
## Run headless with the real arena, including navigation and guardrails.
const Arena = preload("res://scripts/arena_builder.gd")
const Robot = preload("res://scripts/robot_controller.gd")
const Snapshot = preload("res://scripts/snapshot_codec.gd")
const F = preload("res://scripts/field_layout.gd")
var failures := 0
var count := 0

func check(ok: bool, label: String) -> void:
	count += 1
	if not ok:
		failures += 1
		push_error(label)

func _ready() -> void:
	MatchRules.set_physics_process(false)
	add_child(Arena.new())
	await get_tree().physics_frame
	await get_tree().physics_frame
	await _check_access()
	_check_cards()
	print("Assembly checks: %d, failures: %d" % [count, failures])
	get_tree().quit(1 if failures else 0)

func _check_access() -> void:
	var carts := []
	for blue in [false, true]:
		var start := F.side(Vector2(13.35, 10.55), blue)
		var pad := F.side(Vector2(13.35, 8.32), blue)
		var target := Vector3(pad.x, 0.4, F.SIZE.y - pad.y)
		var path := NavigationServer3D.map_get_path(get_world_3d().navigation_map,
				GameConfig.rm_to_godot(start.x, start.y, F.DECK_HEIGHT), target, true, 1)
		check(not path.is_empty() and path[-1].distance_to(target) < 0.12, "Navigation to %s" % pad)
		var across := PhysicsRayQueryParameters3D.create(target + Vector3.UP * 0.10, Vector3(14, 0.5, 7.5), 1)
		check(not get_world_3d().direct_space_state.intersect_ray(across).is_empty(), "Solid core at %s" % pad)
		for arch in GameConfig.ARCHETYPES:
			var cart := CharacterBody3D.new()
			var half_size := Robot.configure_chassis(cart, GameConfig.ARCHETYPES[arch])
			cart.collision_mask &= ~2
			cart.position = GameConfig.rm_to_godot(start.x, start.y, F.DECK_HEIGHT + .03)
			add_child(cart)
			carts.append([cart, start, pad, blue, half_size, arch])
	# Drive across the former invisible wall, then back down the same ramp.
	for going_up in [true, false]:
		for tick in 2 * Engine.physics_ticks_per_second:
			await get_tree().physics_frame
			for c in carts:
				var body: CharacterBody3D = c[0]
				var dest: Vector2 = c[2] if going_up else c[1]
				var offset := Vector2(dest.x - body.position.x, F.SIZE.y - dest.y - body.position.z)
				var drive := (offset * 15.0).limit_length(2.1)
				body.velocity = Vector3(drive.x, -0.17, drive.y)
				body.move_and_slide()
		for c in carts:
			var pos: Vector3 = c[0].position
			var q := Vector2(pos.x, F.SIZE.y - pos.z)
			var label := "%s %s at %s" % [c[5], "up" if going_up else "down", pos]
			check(q.distance_to(c[2] if going_up else c[1]) < 0.07, "Passage " + label)
			check(F.touches_assembly(q, c[4], c[3]) == going_up, "Zone " + label)
			check(absf(pos.y - (0.4 if going_up else F.DECK_HEIGHT + F.ground(q.y))) < 0.03, "Height " + label)
	for c in carts:
		c[0].free()

func _spawn(team: String, arch: String) -> Robot:
	var r := Robot.new()
	r.robot_id = team + "_" + arch
	r.team = team
	r.archetype = arch
	add_child(r)
	r.set_physics_process(false)
	MatchRules.register_robot(r)
	return r

func _advance(seconds: float) -> void:
	var hz := Engine.physics_ticks_per_second
	for i in roundi(seconds * hz):
		MatchRules.elapsed_s += 1.0 / hz
		MatchRules._step_assembly_penalties(1.0 / hz)

func _check_cards() -> void:
	MatchRules.reset_match()
	var red := _spawn("red", "leg_infantry")
	var ally := _spawn("red", "tunnel_infantry")
	var blue := _spawn("blue", "tunnel_sentry")
	var home := Vector3(13.15, 0.41, 6.70)
	var away := Vector3(14.85, 0.41, 8.30)
	red.position = home
	blue.position = away
	ally.position = Vector3(14.72, 0.34, 9.53)
	_advance(4.0)
	for r in [red, ally, blue]:
		check(r.penalty.next_card_s < 0 and r.hp == r.max_hp, "Own pad and approach are legal")
	red.position = Vector3(15.98, 0.65, 7.85)
	_advance(0.5)
	check(red.penalty.next_card_s > 0.0, "Overhanging chassis counts even above the marking")
	red.position = home
	_advance(0.1)
	red.position = away
	_advance(3.0)
	check(red.penalty.yellow_cards == 0, "Leaving resets continuous dwell, exactly three seconds is legal")
	_advance(0.1)
	check(red.penalty.yellow_cards == 1 and is_equal_approx(red.hp, 0.85 * red.max_hp), "First yellow")
	check(red.penalty.screen_s > 4.8 and ally.penalty.screen_s > 1.8, "Team screen timers")
	check(is_equal_approx(ally.hp, 0.95 * ally.max_hp) and blue.hp == blue.max_hp, "Team damage only")
	var replica := Robot.new()
	replica.robot_id = "client"
	add_child(replica)
	replica.set_physics_process(false)
	# Operator telemetry and referee timers share the same LAN frame.
	red.time_since_combat = 8.0
	MatchRules.operator_action(red, "remote_ammo")
	MatchRules.operator_action(ally, "rune")
	var frame := Snapshot.encode([red.serialize_state(), ally.serialize_state(), blue.serialize_state()],
			MatchRules.serialize_match_state(true))
	check(frame.size() <= 1300, "LAN frame with a card and the team penalty (%d bytes)" % frame.size())
	check(MatchRules.serialize_match_state().teams.red.has("info_wave_snapshot"), "Complete AI input")
	var decoded := Snapshot.decode(frame)
	var state: Dictionary = decoded[1]
	check(state.teams.red.ammo_17mm_bought == 100 and not state.teams.red.outpost_ever_destroyed, "Operator team status")
	check(state.runes.red.initiator == ally.robot_id and state.rune_shaft == MatchRules.rune.shaft, "Live rune in LAN snapshot")
	var client_rune := MatchRules.Rune.new()
	client_rune.teams.blue.lit_blades.append(2)
	client_rune.teams.blue.buff_type = "large"
	client_rune.restore_teams(state.runes)
	check(client_rune.teams == MatchRules.rune_state, "LAN frame clears stale blades and buffs")
	replica.apply_network_state(decoded[0][0])
	check(replica.ammo_delivery_s == 6.0 and replica.time_since_combat == 8.0, "Operator delivery during penalty")
	check(replica.penalty.snapshot() == red.penalty.snapshot(), "Referee state in LAN snapshot")
	replica.apply_network_state(blue.serialize_state())
	check(replica.penalty.next_card_s < 0.0 and replica.penalty.screen_s == 0.0, "Cleared LAN timers")
	check(replica.ammo_delivery_s == 0.0, "Missing delivery timer must clear the previous countdown")
	_advance(5.0)
	check(red.penalty.yellow_cards == 2 and is_equal_approx(red.hp, 0.55 * red.max_hp), "Repeat in five seconds")
	_advance(5.0)
	check(red.penalty.ejected and not red.is_alive and red.hp == 0.0, "Third yellow ejects")
	replica.apply_network_state(red.serialize_state())
	check(replica.penalty.ejected and not replica.is_alive and replica.collision_layer == 0, "Client ejection")
	var gold: float = MatchRules.team_state.red.gold
	check(not MatchRules.try_buyback(red) and MatchRules.team_state.red.gold == gold, "No red-card buyback")
	red._update_timers_and_heat(100.0)
	red.respawn_now()
	check(not red.is_alive and red.collision_layer == 0, "Ejection survives respawn paths")
	blue.position = home
	blue.hp = 1.0
	_advance(3.1)
	check(blue.hp == 1.0 and blue.penalty.chassis_s > 1.8 and blue.penalty.screen_s == 0.0, "Sentry drive lock and HP floor")
	blue.velocity = Vector3(1.0, 0.0, 0.0)
	blue._drive_chassis()
	check(is_zero_approx(blue.velocity.x), "Sentry cannot drive")
	replica.apply_network_state(blue.serialize_state())
	check(replica.global_position.is_equal_approx(blue.global_position) and replica.penalty.chassis_s > 0, "Locked peer position")
	replica.set_player_spin(true)
	check(not replica.spin_top_enabled, "Shift cannot spin a locked chassis")
	blue.position = away
	_advance(31.0)
	check(blue.penalty.chassis_s == 0.0 and blue.penalty.next_card_s < 0.0, "Leave and recover")
	blue.hp = blue.max_hp
	blue.position = home
	_advance(3.1)
	check(blue.penalty.yellow_cards == 2 and is_equal_approx(blue.hp, 0.85 * blue.max_hp), "30s multiplier expiry keeps card count")
	MatchRules.clear_robots()
