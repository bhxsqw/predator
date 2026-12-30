extends Node3D
## Six stationary vehicles exercise the referee for a whole match in 0.1 s ticks.
const Robot = preload("res://scripts/robot_controller.gd")
const Snapshot = preload("res://scripts/snapshot_codec.gd")
var failures := 0
var max_bytes := 0

func check(ok: bool, label: String) -> void:
	if not ok:
		failures += 1
		push_error(label)

func _ready() -> void:
	seed(2027)
	MatchRules.set_physics_process(false)
	MatchRules.reset_match()
	for team in ["red", "blue"]:
		var ts: Dictionary = MatchRules.team_state[team]
		ts.tech_core_cap_level = 0
		ts.dart_accuracy = 1.0
		ts.dart_win_start = [37.0, 247.0]
		ts.radar_coverage = 1.0
		ts.radar_noise_std = 0.0
		for kind in ["leg_infantry", "tunnel_infantry", "tunnel_sentry"]:
			var r := Robot.new()
			r.team = team
			r.robot_id = team + "_" + kind
			r.archetype = kind
			add_child(r)
			r.set_physics_process(false)
			MatchRules.register_robot(r)
			# Opposing radar sees both infantry. Neither half has a post defender.
			var pos := Vector2(1.8, 1.35) if kind == "tunnel_sentry" else Vector2(17.0, 5.0)
			if team == "blue":
				pos = GameConfig.Field.side(pos, true)
			r.position = GameConfig.rm_to_godot(pos.x, pos.y)
			r.ammo = 0
	for tick in range(1, 4201):
		MatchRules._physics_process(0.1)
		for r in MatchRules.robots.values():
			r._update_timers_and_heat(0.1)
		if tick % 100 == 0:
			var states := MatchRules.robots.values().map(func(r): return r.serialize_state())
			var frame := Snapshot.encode(states, MatchRules.serialize_match_state(true))
			max_bytes = maxi(max_bytes, frame.size())
			var decoded := Snapshot.decode(frame)
			check(decoded.size() == 2 and decoded[0].size() == 6, "Decode full LAN frame")
			check(decoded[1].finished == (tick == 4200), "Match end in snapshot")
			check(is_equal_approx(decoded[1].elapsed_s, tick / 10.0), "Match clock in snapshot")
	# Random launch delays can give one team a short lead between post flips.
	var lead: float = MatchRules.team_state.red.control - MatchRules.team_state.blue.control
	var expected := "draw" if absf(lead) <= 0.000001 else ("red" if lead > 0 else "blue")
	check(MatchRules.match_finished and not MatchRules.match_running and MatchRules.winner_team == expected, "Timeout uses final control difference")
	for team in ["red", "blue"]:
		var ts: Dictionary = MatchRules.team_state[team]
		check(ts.gold == 1600 and ts.dart_ammo_rem == 0, "Six periodic grants and four darts")
		check(ts.base_hp == 9400 and not ts.base_armor_open, "Three fixed-target hits")
		check(ts.outpost_hp == 500 and ts.outpost_owner != team, "Undefended post is rebuilt for opponent")
		check(ts.radar_dbl_total_earned == 2 and ts.radar_dbl_active_s == 0, "Two completed radar doubles")
		check(ts.total_damage == 1600, "Actual attack damage")
		check(MatchRules.robots[team + "_tunnel_sentry"].ammo == 600, "Six usable grants before timeout")
	MatchRules.clear_robots()
	print("Match clock failures=", failures, " max frame bytes=", max_bytes)
	get_tree().quit(int(failures > 0))
