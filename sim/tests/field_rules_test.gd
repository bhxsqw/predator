extends Node3D
const Robot = preload("res://scripts/robot_controller.gd")
var failures := 0

func check(ok: bool, msg: String) -> void:
	if not ok:
		failures += 1
		push_error(msg)

func spawn(id: String, team: String) -> Robot:
	var r := Robot.new()
	r.team = team
	r.robot_id = id
	add_child(r)
	r.set_physics_process(false)
	MatchRules.register_robot(r)
	return r

func _ready() -> void:
	MatchRules.set_physics_process(false)
	MatchRules.reset_match()
	var a := spawn("a", "red")
	var b := spawn("b", "red")
	var c := spawn("c", "blue")
	a.position = GameConfig.get_node_godot_pos("R_BASE")
	check(MatchRules.is_at_own_base_buff(a), "Base contact")
	a.position = GameConfig.rm_to_godot(7, 4)
	MatchRules._step_territories(1.99)
	check(MatchRules.is_at_own_base_buff(a) and MatchRules.is_at_legal_ammo_exchange_zone(a), "Leave grace")
	MatchRules._step_territories(0.01)
	check(not MatchRules.is_at_own_base_buff(a) and not MatchRules.is_at_legal_ammo_exchange_zone(a), "Expired grace")
	a.position = GameConfig.rm_to_godot(10.75, 7.5, 0.3)
	check(MatchRules.is_at_central_highland_buff(a), "Initial highland claim")
	c.position = a.position
	check(not MatchRules.is_at_central_highland_buff(c) and MatchRules.is_at_central_highland_buff(a), "Exclusive strip")
	MatchRules.territories.blue_outpost.owner = "red"
	MatchRules.elapsed_s = 181.0
	a.position = GameConfig.get_node_godot_pos("B_FORTRESS")
	MatchRules._step_fortress_breach(6)
	a._power_off()
	b.position = a.position
	MatchRules._step_fortress_breach(4.1)
	check(not MatchRules.team_state.blue.base_armor_open, "No fortress relay")
	check(is_equal_approx(MatchRules.team_state.blue.fortress_breach_progress, 4.1), "Individual fortress progress")
	MatchRules._step_fortress_breach(5.9)
	check(MatchRules.team_state.blue.base_armor_open, "Ten seconds on one robot")
	b.hp = 20
	b.time_since_combat = 7.0
	MatchRules.operator_action(b, "remote_heal")
	check(b.hp == 20 and b.remote_heal_cd == 6, "Order is not delivered immediately")
	b._update_timers_and_heat(5.99)
	check(b.hp == 20, "No early delivery")
	b._update_timers_and_heat(0.01)
	check(b.hp == 110, "Delivery at six seconds")
	MatchRules.operator_action(b, "remote_heal")
	var paid: float = MatchRules.team_state.red.gold
	b._power_off()
	b.respawn_now(true)
	b.hp = 60
	b._update_timers_and_heat(3.0)
	check(not b.weakened and b.chassis_power_limit() == 120.0, "Buyback locks expire before boost")
	b._update_timers_and_heat(3.0)
	check(b.hp == 60 and paid == MatchRules.team_state.red.gold, "Death voids the order without refund")
	b.heat = b.heat_limit
	b.add_shot_heat(10)
	b._step_heat_settlement(3)
	check(b.heat < b.heat_limit and b.overheat_active and b.hp == 60, "Heat lock persists below the cap")
	b._step_heat_settlement(36)
	check(not b.overheat_active and b.heat == 0, "Heat unlock at zero")
	b.add_shot_heat(b.heat_limit + 100)
	b._step_heat_settlement(60)
	check(b.permanent_gun_lock, "Permanent heat lock")
	var armor := MatchRules.Armor.new()
	check(not armor.accept(1, 0, 12) and armor.accept(1, 0, 12.001), "Normal velocity threshold")
	check(not armor.accept(1, 0.049, 25) and armor.accept(1, 0.05, 25), "Per-module interval")
	check(armor.accept(2, 0.05, 25), "Different module")
	for i in 10:
		for side in ["red", "blue"]:
			armor.record_shot(side)
			armor.score(side, "blue" if side == "red" else "red", Vector2.ZERO, Vector2.ONE)
	check(not armor.reinforce("blue", Vector2.ZERO, 59.99), "No early reinforcement")
	check(armor.reinforce("blue", Vector2.ZERO, 60.0), "One charge at one minute")
	check(armor.score("red", "blue", Vector2.ZERO, Vector2.ONE) == 0.5, "Reinforced armor")
	check(armor.score("red", "blue", Vector2.ONE, Vector2.ONE) == 1.5, "Outside reinforced region")
	for i in 15:
		b.update_mark(0.0)
	check(b.radar_progress == 120 and b.radar_vulnerability() == 0.2, "Table 5-30 progress")
	MatchRules.team_state.blue.radar_dbl_active_s = 30
	check(b.radar_vulnerability() == 0.4, "Double radar vulnerability only")
	b.update_mark(2.0)
	check(is_equal_approx(b.radar_vulnerability(), 0.3), "Radar tier after miss")
	MatchRules.clear_robots()
	MatchRules.reset_match()
	MatchRules.destroy_post("blue")
	check(MatchRules.territories.blue_outpost.temporary and not MatchRules.controls_post("blue", "blue"), "Ruins are temporary")
	MatchRules._step_territories(4.99)
	check(MatchRules.team_state.blue.outpost_hp == 0, "No early rebuild")
	MatchRules._step_territories(0.01)
	check(MatchRules.controls_post("red", "blue") and MatchRules.team_state.blue.outpost_hp == 500, "Rebuild for attacker")
	MatchRules.destroy_post("blue")
	MatchRules._step_territories(5.0)
	check(MatchRules.controls_post("blue", "blue"), "Return to original side")
	MatchRules.destroy_post("blue")
	MatchRules._step_territories(4.0)
	var red := spawn("red_attacker", "red")
	var blue := spawn("blue_holder", "blue")
	red.position = GameConfig.get_node_godot_pos("B_OUTPOST")
	blue.position = red.position
	MatchRules._step_territories(0.1)
	check(MatchRules.territories.blue_outpost.contested and MatchRules.territories.blue_outpost.progress == 0.0, "Returning holder interrupts absence even during contest")
	MatchRules.clear_robots()
	MatchRules._step_territories(1.1)
	check(MatchRules.team_state.blue.outpost_hp == 0, "Separate absences cannot add up")
	MatchRules.team_state.blue.tech_core_level = 4
	MatchRules.dart_hit("red", "random_fixed")
	check(MatchRules.team_state.blue.base_hp == 9700 and MatchRules.buffs_suspended("blue"), "Dart bypasses defense")
	MatchRules.dart_hit("red", "moving")
	check(MatchRules.team_state.blue.base_hp == 8900 and MatchRules.team_state.blue.base_armor_open, "Moving target exposes armor")
	MatchRules.team_state.blue.base_hp = 10000
	MatchRules.team_state.red.control = 4
	MatchRules.team_state.blue.control = 3
	MatchRules.team_state.red.base_hp = 9999
	MatchRules._finish_match_by_timeout()
	check(MatchRules.winner_team == "red", "One point wins before structures")
	print("Field rules failures=", failures)
	get_tree().quit(int(failures > 0))
