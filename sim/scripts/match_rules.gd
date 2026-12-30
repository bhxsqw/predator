extends Node
## Authoritative RMUC 2027 V1.0.0 Match Rules Engine (Base/Outpost HP, 4 Territories, Economy, Supply, Armor Hit Routing).

signal hit_event(target_id: String, attacker_id: String, damage: float, target_type: String)
signal econ_notice(robot_id: String, message: String, ok: bool)

const BASE_MAX_HP := 10000.0
const OUTPOST_MAX_HP := 1000.0

var match_running: bool = false
var match_finished: bool = false
var winner_team: String = "" # "red", "blue", "draw", or ""
var end_reason: String = ""
var elapsed_s: float = 0.0
var duration_s: float = 420.0
var last_periodic_min: int = 0

func _make_default_team_state(team_name: String) -> Dictionary:
	# Correlated Virtual Heavy tiers (Strong = fast + Lv.3-4 cap + reliable; Weak = slow + Lv.1-2 cap + fail-prone)
	var u := randf()
	var cap_lv := 2
	var time_mult := 1.0
	var fail_scale := 1.0
	if u < 0.10:
		cap_lv = 0
		time_mult = 1.60
		fail_scale = 1.50
	elif u < 0.35:
		cap_lv = 1 if randf() < 0.60 else 2
		time_mult = randf_range(1.25, 1.65)
		fail_scale = randf_range(1.15, 1.50)
	elif u < 0.70:
		cap_lv = 2 if randf() < 0.50 else 3
		time_mult = randf_range(0.95, 1.25)
		fail_scale = randf_range(0.85, 1.15)
	else:
		cap_lv = 3 if randf() < 0.45 else 4
		time_mult = randf_range(0.58, 0.85)
		fail_scale = randf_range(0.45, 0.75)
	# v11.2/v11.5: Official RMUC 2027 Own-Half Visual Radar (ego_x <= 15m) + Sec 5.7.4 Info Wave ('解析波')
	# Live Godot matches keep both Radar & Info Wave reliably online (strictly obeying official legality bounds!)
	# while C++ RL training retains full failure/dropout randomization for sim-to-real robustness.
	var r_on := true
	var r_cov := randf_range(0.86, 0.96)
	var r_noise := randf_range(0.30, 0.52)
	var iw_prob := randf_range(0.82, 0.95)
	return {
		"base_hp": BASE_MAX_HP, "base_min_hp": BASE_MAX_HP, "base_armor_open": false,
		"base_armor_temp_open_s": 0.0, "base_buff_disabled_s": 0.0, "outpost_buff_disabled_s": 0.0,
		"fortress_breach_progress": 0.0, "fortress_breach_retain": 0.0,
		"fortress_reserve_used": 0.0, "fortress_reserve_ammo": 100.0,
		"outpost_hp": OUTPOST_MAX_HP, "outpost_owner": team_name, "outpost_ever_destroyed": false,
		"gold": 800.0, "control": 0.0, "ammo_17mm_bought": 0,
		"total_damage": 0.0, "robot_damage": 0.0, "kills": 0,
		"tech_core_level": 0, "tech_core_cap_level": cap_lv,
		"tech_core_time_mult": time_mult, "tech_core_fail_scale": fail_scale,
		"tech_core_attempt_jitter": randf_range(0.85, 1.18),
		"tech_core_progress_s": 0.0, "tech_core_cooldown_s": randf_range(6.0, 12.0),
		"tech_core_income_per_10s": 0.0, "tech_core_income_timer_s": 0.0,
		"radar_on": r_on, "radar_coverage": r_cov, "radar_noise_std": r_noise,
		"radar_own_half_contacts": [],
		"info_wave_decode_prob": iw_prob, "info_wave_last_t": 0.0,
		"info_wave_fresh": true, "info_wave_sample_accum": 0.0,
		"info_wave_seq": 0,
		"info_wave_snapshot": {},
		"radar_vuln_enabled": true, "radar_mark_rate": randf_range(0.020, 0.032),
		"radar_mark_prog": 0.0, "radar_dbl_charges": 0, "radar_dbl_total_earned": 0,
		"radar_dbl_active_s": 0.0, "radar_dbl_cd_s": 0.0,
		"dart_enabled": true, "dart_accuracy": randf_range(0.68, 0.90),
		"dart_ammo_rem": 4, "dart_cur_win": -1,
		"dart_win_start": [randf_range(65.0, 95.0), randf_range(210.0, 260.0)],
		"dart_win_dur": 25.0, "dart_salvo_fired": 0, "dart_fire_cd": 0.0,
		"recent_dart_hit_s": 0.0,
	}

var team_state := {
	"red": {
		"base_hp": BASE_MAX_HP, "base_min_hp": BASE_MAX_HP, "base_armor_open": false,
		"base_armor_temp_open_s": 0.0, "base_buff_disabled_s": 0.0, "outpost_buff_disabled_s": 0.0,
		"fortress_breach_progress": 0.0, "fortress_breach_retain": 0.0,
		"fortress_reserve_used": 0.0, "fortress_reserve_ammo": 100.0,
		"outpost_hp": OUTPOST_MAX_HP, "outpost_owner": "red", "outpost_ever_destroyed": false,
		"gold": 800.0, "control": 0.0, "ammo_17mm_bought": 0,
		"total_damage": 0.0, "robot_damage": 0.0, "kills": 0,
		"tech_core_level": 0, "tech_core_cap_level": 2,
		"tech_core_time_mult": 1.0, "tech_core_fail_scale": 1.0,
		"tech_core_attempt_jitter": 1.0,
		"tech_core_progress_s": 0.0, "tech_core_cooldown_s": 8.0,
		"tech_core_income_per_10s": 0.0, "tech_core_income_timer_s": 0.0,
		"radar_on": true, "radar_coverage": 0.92, "radar_noise_std": 0.40,
		"radar_own_half_contacts": [],
		"info_wave_decode_prob": 0.88, "info_wave_last_t": 0.0,
		"info_wave_fresh": true, "info_wave_sample_accum": 0.0,
		"info_wave_seq": 0, "info_wave_snapshot": {},
		"radar_vuln_enabled": true, "radar_mark_rate": 0.025,
		"radar_mark_prog": 0.0, "radar_dbl_charges": 0, "radar_dbl_total_earned": 0,
		"radar_dbl_active_s": 0.0, "radar_dbl_cd_s": 0.0,
		"dart_enabled": true, "dart_accuracy": 0.78,
		"dart_ammo_rem": 4, "dart_cur_win": -1,
		"dart_win_start": [75.0, 225.0],
		"dart_win_dur": 25.0, "dart_salvo_fired": 0, "dart_fire_cd": 0.0,
		"recent_dart_hit_s": 0.0,
	},
	"blue": {
		"base_hp": BASE_MAX_HP, "base_min_hp": BASE_MAX_HP, "base_armor_open": false,
		"base_armor_temp_open_s": 0.0, "base_buff_disabled_s": 0.0, "outpost_buff_disabled_s": 0.0,
		"fortress_breach_progress": 0.0, "fortress_breach_retain": 0.0,
		"fortress_reserve_used": 0.0, "fortress_reserve_ammo": 100.0,
		"outpost_hp": OUTPOST_MAX_HP, "outpost_owner": "blue", "outpost_ever_destroyed": false,
		"gold": 800.0, "control": 0.0, "ammo_17mm_bought": 0,
		"total_damage": 0.0, "robot_damage": 0.0, "kills": 0,
		"tech_core_level": 0, "tech_core_cap_level": 2,
		"tech_core_time_mult": 1.0, "tech_core_fail_scale": 1.0,
		"tech_core_attempt_jitter": 1.0,
		"tech_core_progress_s": 0.0, "tech_core_cooldown_s": 8.0,
		"tech_core_income_per_10s": 0.0, "tech_core_income_timer_s": 0.0,
		"radar_on": true, "radar_coverage": 0.92, "radar_noise_std": 0.40,
		"radar_own_half_contacts": [],
		"info_wave_decode_prob": 0.88, "info_wave_last_t": 0.0,
		"info_wave_fresh": true, "info_wave_sample_accum": 0.0,
		"info_wave_seq": 0, "info_wave_snapshot": {},
		"radar_vuln_enabled": true, "radar_mark_rate": 0.025,
		"radar_mark_prog": 0.0, "radar_dbl_charges": 0, "radar_dbl_total_earned": 0,
		"radar_dbl_active_s": 0.0, "radar_dbl_cd_s": 0.0,
		"dart_enabled": true, "dart_accuracy": 0.78,
		"dart_ammo_rem": 4, "dart_cur_win": -1,
		"dart_win_start": [75.0, 225.0],
		"dart_win_dur": 25.0, "dart_salvo_fired": 0, "dart_fire_cd": 0.0,
		"recent_dart_hit_s": 0.0,
	},
}

# 4 Official Territories (5s continuous capture; Outpost rebuilds at 500 HP when flipped or held uncontested!)
var territories := {
	"red_outpost": {"owner": "red", "progress": 0.0, "rebuild_progress": 0.0, "contested": false, "contester": "", "nodes": ["R_OUTPOST", "R_CENTRAL_BUFF"]},
	"blue_outpost": {"owner": "blue", "progress": 0.0, "rebuild_progress": 0.0, "contested": false, "contester": "", "nodes": ["B_OUTPOST", "B_CENTRAL_BUFF"]},
	"red_base": {"owner": "red", "progress": 0.0, "rebuild_progress": 0.0, "contested": false, "contester": "", "nodes": ["R_BASE", "R_FORTRESS"]},
	"blue_base": {"owner": "blue", "progress": 0.0, "rebuild_progress": 0.0, "contested": false, "contester": "", "nodes": ["B_BASE", "B_FORTRESS"]},
}

# Official RMUC 2027 Energy Mechanism (Small Rune / Large Rune) activation pads & windows
# Ground-level (z=0.0) directly below the Central Highland edge, head-on facing each team's Energy Mechanism face!
const RUNE_PAD_RM := {
	"red": Vector3(10.18, 11.32, 0.0),
	"blue": Vector3(17.82, 3.68, 0.0),
}
const SMALL_RUNE_WINDOWS := [[5.0, 88.0], [92.0, 178.0]]
const LARGE_RUNE_WINDOWS := [[182.0, 250.0], [257.0, 325.0], [332.0, 405.0]]
var rune_state: Dictionary = {}
var rune_rotor: Node3D = null
var rune_rotor_omega: float = 1.047

func _make_default_rune_state() -> Dictionary:
	return {
		"window_type": "",
		"window_key": "",
		"activated_keys": {},
		"progress_s": 0.0,
		"req_s": 5.0,
		"lit_count": 0,
		"lit_blades": [],
		"active_blade": 0,
		"last_hit_s": 0.0,
		"buff_type": "",
		"buff_remaining_s": 0.0,
		"atk_mult": 1.0,
		"def_bonus": 0.0,
		"cooling_mult": 1.0,
		"activating_robot": "",
	}

func register_rune_mechanism(rotor: Node3D) -> void:
	rune_rotor = rotor

func is_robot_on_rune_pad(robot: Node) -> bool:
	if not is_instance_valid(robot) or not robot.is_alive or robot.weakened:
		return false
	if robot.archetype == "tunnel_sentry":
		return false
	var pad_pos := get_rune_pad_godot_pos(robot.team)
	var r_rm_z: float = GameConfig.godot_to_rm(robot.global_position).z
	if r_rm_z > 0.25:
		return false
	var hdist: float = Vector2(robot.global_position.x - pad_pos.x, robot.global_position.z - pad_pos.z).length()
	return hdist <= 1.45

func get_active_rune_target(team: String) -> Dictionary:
	if not is_instance_valid(rune_rotor) or not is_rune_window_open(team):
		return {"valid": false}
	var rs: Dictionary = rune_state.get(team, {})
	var active_b: int = int(rs.get("active_blade", -1))
	var blades: Array = rune_rotor.get_meta("red_blades" if team == "red" else "blue_blades", [])
	for binfo in blades:
		if int(binfo.get("idx", -1)) == active_b:
			var b_root: Node3D = binfo.get("root", null)
			if is_instance_valid(b_root):
				var pivot := rune_rotor.global_position
				var bpos := b_root.global_position
				var rot_axis := rune_rotor.global_transform.basis.z.normalized()
				var vel := (rot_axis * rune_rotor_omega).cross(bpos - pivot)
				return {"valid": true, "pos": bpos, "vel": vel, "blade_idx": active_b}
	return {"valid": false}

func _pick_next_rune_blade(lit_blades: Array) -> int:
	var cands: Array = []
	for i in range(5):
		if not lit_blades.has(i):
			cands.append(i)
	if cands.is_empty():
		return -1
	return int(cands[randi() % cands.size()])

func apply_rune_blade_hit(target_team: String, blade_idx: int, shooter_id: String) -> bool:
	if not is_authority() or not match_running:
		return false
	if not is_rune_window_open(target_team):
		return false
	if not robots.has(shooter_id):
		return false
	var shooter: Node = robots[shooter_id]
	if not is_instance_valid(shooter) or shooter.team != target_team or not is_robot_on_rune_pad(shooter):
		return false
	if shooter.control_mode != "rl_ai" and not operator_rune_open(target_team):
		return false
	var rs: Dictionary = rune_state.get(target_team, {})
	if int(rs.get("active_blade", -1)) != blade_idx:
		return false
	var lit_blades: Array = rs.get("lit_blades", [])
	if lit_blades.has(blade_idx):
		return false
	lit_blades.append(blade_idx)
	rs["lit_blades"] = lit_blades
	rs["lit_count"] = lit_blades.size()
	rs["last_hit_s"] = elapsed_s
	rs["progress_s"] = float(lit_blades.size())
	rs["req_s"] = 5.0
	if lit_blades.size() >= 5:
		var cur_wkey: String = str(rs.get("window_key", ""))
		var cur_wtype: String = str(rs.get("window_type", "small"))
		var act_keys: Dictionary = rs.get("activated_keys", {})
		act_keys[cur_wkey] = true
		rs["activated_keys"] = act_keys
		rs["active_blade"] = -1
		rs["activating_robot"] = ""
		rs["buff_type"] = cur_wtype
		rs["buff_remaining_s"] = 45.0
		rs["def_bonus"] = 0.25
		rs["atk_mult"] = 2.0 if cur_wtype == "large" else 1.0
		rs["cooling_mult"] = 2.0 if cur_wtype == "large" else 1.0
		var t_lbl := "红方" if target_team == "red" else "蓝方"
		var r_lbl := "大能量机关 (2×攻击/2×冷却/+25%%防御 45s)" if cur_wtype == "large" else "小能量机关 (+25%%防御 45s)"
		emit_signal("econ_notice", "", "%s步兵打符完成 [5/5] 激活%s!" % [t_lbl, r_lbl], true)
	else:
		rs["active_blade"] = _pick_next_rune_blade(lit_blades)
	return true

var robots: Dictionary = {} # robot_id -> CharacterBody3D
var outposts: Dictionary = {} # team -> { "root": Node3D, "rotor": Node3D, "plates": Array }
var bases: Dictionary = {} # team -> { "root": Node3D, "plates": Array }

func is_authority() -> bool:
	if not multiplayer.has_multiplayer_peer():
		return true
	return multiplayer.is_server()

func reset_match() -> void:
	elapsed_s = 0.0
	last_periodic_min = 0
	match_running = true
	match_finished = false
	winner_team = ""
	end_reason = ""
	team_state = {
		"red": _make_default_team_state("red"),
		"blue": _make_default_team_state("blue"),
	}
	territories["red_outpost"]["owner"] = "red"
	territories["blue_outpost"]["owner"] = "blue"
	territories["red_base"]["owner"] = "red"
	territories["blue_base"]["owner"] = "blue"
	for k in territories.keys():
		territories[k]["progress"] = 0.0
		territories[k]["rebuild_progress"] = 0.0
		territories[k]["contested"] = false
		territories[k]["contester"] = ""
	rune_state = {
		"red": _make_default_rune_state(),
		"blue": _make_default_rune_state(),
	}

func register_robot(robot: Node) -> void:
	robots[robot.robot_id] = robot

func unregister_robot(robot_id: String) -> void:
	robots.erase(robot_id)

func clear_robots() -> void:
	robots.clear()

func get_all_robots() -> Array:
	return robots.values()

func get_base_hp(team: String) -> float:
	return float(team_state.get(team, {}).get("base_hp", BASE_MAX_HP))

func get_logistics_lambda(team: String) -> float:
	var dmg := BASE_MAX_HP - get_base_hp(team)
	return clampf(1.0 - dmg / 20000.0, 0.5, 1.0)

func _physics_process(delta: float) -> void:
	if not match_running or not is_authority():
		return

	elapsed_s = minf(duration_s, elapsed_s + delta)
	if elapsed_s >= duration_s:
		_finish_match_by_timeout()
		return

	# Periodic gold grants: +100/min for minutes 1..5, +300 at minute 6
	var cur_min := int(elapsed_s / 60.0)
	if cur_min > last_periodic_min and cur_min <= 6:
		last_periodic_min = cur_min
		var grant := 300.0 if cur_min == 6 else 100.0
		team_state["red"]["gold"] += grant
		team_state["blue"]["gold"] += grant

	_step_virtual_heavy_tech_core(delta)
	_step_radar_and_info_wave(delta)
	_step_radar_vuln_and_darts(delta)
	_step_energy_mechanism(delta)
	_step_supply_and_outpost_heal(delta)
	_step_territories(delta)
	_step_fortress_breach(delta)

func get_rune_pad_godot_pos(team: String) -> Vector3:
	var p: Vector3 = RUNE_PAD_RM.get(team, RUNE_PAD_RM["red"])
	return GameConfig.rm_to_godot(p.x, p.y, p.z)

func is_rune_window_open(team: String) -> bool:
	var rs: Dictionary = rune_state.get(team, {})
	var wkey: String = str(rs.get("window_key", ""))
	if wkey == "":
		return false
	var act_keys: Dictionary = rs.get("activated_keys", {})
	return not act_keys.has(wkey)

func is_robot_activating_rune(robot: Node) -> bool:
	if not is_instance_valid(robot):
		return false
	var rs: Dictionary = rune_state.get(robot.team, {})
	return str(rs.get("activating_robot", "")) == str(robot.robot_id)

func operator_rune_open(team: String) -> bool:
	var rs: Dictionary = rune_state.get(team, {})
	return is_rune_window_open(team) and float(rs.get("operator_until", 0.0)) > elapsed_s

func can_open_rune(robot: Node) -> bool:
	return is_robot_on_rune_pad(robot) and robot.ammo > 0 and is_rune_window_open(robot.team) and not operator_rune_open(robot.team)

func get_rune_atk_mult(team: String) -> float:
	var rs: Dictionary = rune_state.get(team, {})
	return float(rs.get("atk_mult", 1.0)) if float(rs.get("buff_remaining_s", 0.0)) > 0.0 else 1.0

func get_rune_def_bonus(team: String) -> float:
	var rs: Dictionary = rune_state.get(team, {})
	return float(rs.get("def_bonus", 0.0)) if float(rs.get("buff_remaining_s", 0.0)) > 0.0 else 0.0

func get_rune_cooling_mult(team: String) -> float:
	var rs: Dictionary = rune_state.get(team, {})
	return float(rs.get("cooling_mult", 1.0)) if float(rs.get("buff_remaining_s", 0.0)) > 0.0 else 1.0

func _step_energy_mechanism(delta: float) -> void:
	if rune_state.is_empty():
		rune_state = {"red": _make_default_rune_state(), "blue": _make_default_rune_state()}
	var cur_wtype := ""
	var cur_wkey := ""
	var req_s := 5.0
	for i in range(SMALL_RUNE_WINDOWS.size()):
		var w: Array = SMALL_RUNE_WINDOWS[i]
		if elapsed_s >= float(w[0]) and elapsed_s <= float(w[1]):
			cur_wtype = "small"
			cur_wkey = "small_%d" % i
			req_s = 5.0
			break
	if cur_wtype == "":
		for i in range(LARGE_RUNE_WINDOWS.size()):
			var w: Array = LARGE_RUNE_WINDOWS[i]
			if elapsed_s >= float(w[0]) and elapsed_s <= float(w[1]):
				cur_wtype = "large"
				cur_wkey = "large_%d" % i
				req_s = 6.5
				break

	for t_key in ["red", "blue"]:
		var rs: Dictionary = rune_state[t_key]
		if float(rs.get("buff_remaining_s", 0.0)) > 0.0:
			var rem: float = maxf(0.0, float(rs["buff_remaining_s"]) - delta)
			rs["buff_remaining_s"] = rem
			if rem <= 0.0:
				rs["buff_type"] = ""
				rs["atk_mult"] = 1.0
				rs["def_bonus"] = 0.0
				rs["cooling_mult"] = 1.0

		if str(rs.get("window_key", "")) != cur_wkey:
			rs["operator_until"] = 0.0
			rs["window_type"] = cur_wtype
			rs["window_key"] = cur_wkey
			rs["req_s"] = 5.0
			rs["progress_s"] = 0.0
			rs["lit_count"] = 0
			rs["lit_blades"] = []
			rs["active_blade"] = randi() % 5 if cur_wkey != "" else -1
			rs["last_hit_s"] = elapsed_s
			rs["activating_robot"] = ""

		var act_keys: Dictionary = rs.get("activated_keys", {})
		if cur_wkey == "" or act_keys.has(cur_wkey):
			rs["activating_robot"] = ""
			rs["active_blade"] = -1
			continue

		if int(rs.get("active_blade", -1)) < 0:
			rs["active_blade"] = _pick_next_rune_blade(rs.get("lit_blades", []))

		var activator: Node = null
		for r in robots.values():
			if not is_instance_valid(r) or r.team != t_key:
				continue
			if int(r.ammo) < 1:
				continue
			if is_robot_on_rune_pad(r) and (r.control_mode == "rl_ai" or operator_rune_open(r.team)):
				activator = r
				break

		if is_instance_valid(activator):
			rs["activating_robot"] = str(activator.robot_id)
		else:
			rs["activating_robot"] = ""
			# If nobody is on the pad and no blade was hit for >5.5s, reset incomplete sequence
			if int(rs.get("lit_count", 0)) > 0 and (elapsed_s - float(rs.get("last_hit_s", 0.0))) > 5.5:
				rs["lit_count"] = 0
				rs["lit_blades"] = []
				rs["progress_s"] = 0.0
				rs["active_blade"] = randi() % 5

func get_tech_core_def_bonus(team: String) -> float:
	var lv: int = clampi(int(team_state.get(team, {}).get("tech_core_level", 0)), 0, 4)
	return float(GameConfig.TC_DEF_BONUS[lv])

func get_infantry_level_cap(team: String) -> int:
	var lv: int = clampi(int(team_state.get(team, {}).get("tech_core_level", 0)), 0, 4)
	return int(GameConfig.INF_LEVEL_CAP_BY_TC[lv])

func _step_virtual_heavy_tech_core(delta: float) -> void:
	for t_key in ["red", "blue"]:
		var ts: Dictionary = team_state[t_key]
		var inc10: float = float(ts.get("tech_core_income_per_10s", 0.0))
		if inc10 > 0.0:
			var tmr: float = float(ts.get("tech_core_income_timer_s", 0.0)) + delta
			while tmr >= 10.0:
				tmr -= 10.0
				ts["gold"] = float(ts["gold"]) + inc10
			ts["tech_core_income_timer_s"] = tmr
		var cd: float = float(ts.get("tech_core_cooldown_s", 0.0))
		if cd > 0.0:
			ts["tech_core_cooldown_s"] = maxf(0.0, cd - delta)
			continue
		var lv: int = int(ts.get("tech_core_level", 0))
		var cap_lv: int = int(ts.get("tech_core_cap_level", 0))
		if lv < cap_lv and lv < 4 and elapsed_s >= float(GameConfig.TC_UNLOCK_S[lv]):
			var req_t: float = float(GameConfig.TC_BASE_TIME_S[lv]) * float(ts.get("tech_core_time_mult", 1.0)) * float(ts.get("tech_core_attempt_jitter", 1.0))
			var prog: float = float(ts.get("tech_core_progress_s", 0.0)) + delta
			if prog >= req_t:
				ts["tech_core_progress_s"] = 0.0
				var fail_sc: float = float(ts.get("tech_core_fail_scale", 1.0))
				var p_fail: float = clampf(float(GameConfig.TC_BASE_FAIL[lv]) * fail_sc, 0.02, 0.72)
				ts["tech_core_attempt_jitter"] = randf_range(0.85, 1.18)
				var t_lbl := "红方" if t_key == "red" else "蓝方"
				if randf() < p_fail:
					ts["tech_core_cooldown_s"] = 10.0
					var p_dmg: float = clampf(0.22 * fail_sc, 0.05, 0.45)
					if randf() < p_dmg:
						ts["tech_core_cap_level"] = lv
						emit_signal("econ_notice", "", "%s虚拟重装兑换 Lv.%d 机构受损，锁定于 Lv.%d" % [t_lbl, lv + 1, lv], false)
				else:
					lv += 1
					ts["tech_core_level"] = lv
					ts["tech_core_income_per_10s"] = inc10 + float(GameConfig.TC_INC_STEP[lv - 1])
					ts["tech_core_cooldown_s"] = 18.0
					for r in robots.values():
						if is_instance_valid(r) and r.team == t_key and r.has_method("sync_infantry_level"):
							r.sync_infantry_level(true)
					var def_s := (" · 全队防御+%d%%" % int(round(GameConfig.TC_DEF_BONUS[lv] * 100.0))) if float(GameConfig.TC_DEF_BONUS[lv]) > 0.0 else ""
					emit_signal("econ_notice", "", "%s虚拟重装兑换 Lv.%d 科技核心! (+%d 金币/10s%s)" % [t_lbl, lv, int(ts["tech_core_income_per_10s"]), def_s], true)
			else:
				ts["tech_core_progress_s"] = prog

func _step_radar_vuln_and_darts(delta: float) -> void:
	## v13.0: Official Radar Double Vulnerability ('双倍易伤') & Dart System ('飞镖系统') 1:1 with C++ engine!
	for t_key in ["red", "blue"]:
		var opp_key := "blue" if t_key == "red" else "red"
		var ts: Dictionary = team_state[t_key]
		var t_lbl := "红方" if t_key == "red" else "蓝方"
		var o_lbl := "蓝方" if t_key == "red" else "红方"

		var dbl_act: float = float(ts.get("radar_dbl_active_s", 0.0))
		if dbl_act > 0.0:
			ts["radar_dbl_active_s"] = maxf(0.0, dbl_act - delta)
		var dbl_cd: float = float(ts.get("radar_dbl_cd_s", 0.0))
		if dbl_cd > 0.0:
			ts["radar_dbl_cd_s"] = maxf(0.0, dbl_cd - delta)

		if bool(ts.get("radar_vuln_enabled", false)) and bool(ts.get("radar_on", false)) and int(ts.get("radar_dbl_total_earned", 0)) < 2:
			var tracked_cnt := 0
			for r in robots.values():
				if is_instance_valid(r) and r.team == opp_key and r.is_alive and not r.weakened:
					tracked_cnt += 1
			if tracked_cnt > 0:
				var prog: float = float(ts.get("radar_mark_prog", 0.0)) + float(ts.get("radar_mark_rate", 0.024)) * (0.40 + 0.25 * float(tracked_cnt)) * delta
				if prog >= 1.0:
					ts["radar_mark_prog"] = 0.0
					ts["radar_dbl_charges"] = mini(2, int(ts.get("radar_dbl_charges", 0)) + 1)
					ts["radar_dbl_total_earned"] = int(ts.get("radar_dbl_total_earned", 0)) + 1
				else:
					ts["radar_mark_prog"] = prog

		if int(ts.get("radar_dbl_charges", 0)) > 0 and float(ts.get("radar_dbl_active_s", 0.0)) <= 0.0 and float(ts.get("radar_dbl_cd_s", 0.0)) <= 0.0 and elapsed_s >= 40.0:
			var own_fighting := false
			var opp_ready := 0
			for r in robots.values():
				if not is_instance_valid(r) or not r.is_alive:
					continue
				if r.team == t_key and r.time_since_combat < 3.5:
					own_fighting = true
				elif r.team == opp_key and not r.weakened:
					opp_ready += 1
			if own_fighting or opp_ready >= 2:
				ts["radar_dbl_charges"] = int(ts["radar_dbl_charges"]) - 1
				ts["radar_dbl_active_s"] = 30.0
				ts["radar_dbl_cd_s"] = 45.0
				emit_signal("econ_notice", "", "%s雷达触发全场双倍易伤! (%s承受+100%%易伤 30s)" % [t_lbl, o_lbl], true)

		var r_hit: float = float(ts.get("recent_dart_hit_s", 0.0))
		if r_hit > 0.0:
			ts["recent_dart_hit_s"] = maxf(0.0, r_hit - delta)
		# Official RMUC 2027 Sec 5.7.3: Dart hit disables building buffs for 30s & exposes Base armor for 30s
		for tk_timer in ["outpost_buff_disabled_s", "base_buff_disabled_s", "base_armor_temp_open_s"]:
			var tv: float = float(ts.get(tk_timer, 0.0))
			if tv > 0.0:
				ts[tk_timer] = maxf(0.0, tv - delta)

		if bool(ts.get("dart_enabled", false)) and int(ts.get("dart_ammo_rem", 0)) > 0:
			var wins: Array = ts.get("dart_win_start", [75.0, 225.0])
			var wdur: float = float(ts.get("dart_win_dur", 25.0))
			var active_w := -1
			for wi in range(wins.size()):
				var ws := float(wins[wi])
				if elapsed_s >= ws and elapsed_s <= ws + wdur:
					active_w = wi
					break
			if active_w >= 0:
				if int(ts.get("dart_cur_win", -1)) != active_w:
					ts["dart_cur_win"] = active_w
					ts["dart_salvo_fired"] = 0
					ts["dart_fire_cd"] = randf_range(2.0, 3.8)
					emit_signal("econ_notice", "", "%s飞镖发射舱门开启! (第%d轮，每轮2发/全场限4发)" % [t_lbl, active_w + 1], true)
				if int(ts.get("dart_salvo_fired", 0)) < 2 and int(ts.get("dart_ammo_rem", 0)) > 0:
					var fcd: float = float(ts.get("dart_fire_cd", 0.0)) - delta
					if fcd <= 0.0:
						ts["dart_fire_cd"] = randf_range(2.2, 3.6)
						ts["dart_salvo_fired"] = int(ts["dart_salvo_fired"]) + 1
						ts["dart_ammo_rem"] = int(ts["dart_ammo_rem"]) - 1
						if randf() < float(ts.get("dart_accuracy", 0.78)):
							var ots: Dictionary = team_state[opp_key]
							var opp_def_mult: float = 1.0 - get_tech_core_def_bonus(opp_key)
							if float(ots.get("outpost_hp", 0.0)) > 0.0:
								var d_dmg := minf(float(ots["outpost_hp"]), 350.0 * opp_def_mult)
								ots["outpost_hp"] = maxf(0.0, float(ots["outpost_hp"]) - d_dmg)
								ts["total_damage"] = float(ts.get("total_damage", 0.0)) + d_dmg
								ots["outpost_buff_disabled_s"] = 30.0
								if float(ots["outpost_hp"]) <= 0.0:
									ots["outpost_ever_destroyed"] = true
								emit_signal("econ_notice", "", "%s飞镖命中%s前哨站! (-%.0f HP, 增益禁用30s, 剩余 %.0f)" % [t_lbl, o_lbl, d_dmg, float(ots["outpost_hp"])], true)
							else:
								var b_dmg := minf(float(ots["base_hp"]), 500.0 * opp_def_mult)
								ots["base_hp"] = maxf(0.0, float(ots["base_hp"]) - b_dmg)
								ts["total_damage"] = float(ts.get("total_damage", 0.0)) + b_dmg
								ots["base_min_hp"] = minf(float(ots.get("base_min_hp", BASE_MAX_HP)), float(ots["base_hp"]))
								ots["base_buff_disabled_s"] = 30.0
								ots["base_armor_temp_open_s"] = 30.0
								if float(ots["base_hp"]) <= 4000.0:
									ots["base_armor_open"] = true
								if float(ots["base_hp"]) <= 0.0:
									_finish_match_by_ko(t_key, "飞镖击毁%s基地" % o_lbl)
								emit_signal("econ_notice", "", "%s飞镖命中%s基地! (-%.0f HP, 护甲暴露+增益禁用30s, 剩余 %.0f)" % [t_lbl, o_lbl, b_dmg, float(ots["base_hp"])], true)
							ts["recent_dart_hit_s"] = 12.0
					else:
						ts["dart_fire_cd"] = fcd

func is_team_double_vulnerable(target_team: String) -> bool:
	var opp := "blue" if target_team == "red" else "red"
	return float(team_state.get(opp, {}).get("radar_dbl_active_s", 0.0)) > 0.0

func _step_radar_and_info_wave(delta: float) -> void:
	## Official RMUC 2027 Own-Half Visual Radar (ego_x <= 15.0m) + Sec 5.7.4 Info Wave ('解析波')!
	for t_key in ["red", "blue"]:
		var opp_key := "blue" if t_key == "red" else "red"
		var ts: Dictionary = team_state[t_key]
		if not bool(ts.get("radar_on", false)):
			ts["info_wave_fresh"] = false
			ts["radar_own_half_contacts"] = []
			ts["info_wave_snapshot"] = {}
			continue
		var acc: float = float(ts.get("info_wave_sample_accum", 0.0)) + delta
		if acc >= 0.25:
			acc -= 0.25
			var cov: float = float(ts.get("radar_coverage", 0.90))
			var nstd: float = float(ts.get("radar_noise_std", 0.40))
			var prev_contacts: Array = ts.get("radar_own_half_contacts", [])
			var by_id: Dictionary = {}
			for c in prev_contacts:
				if typeof(c) == TYPE_DICTIONARY:
					var age_n: float = float(c.get("age", 0.0)) + 0.25
					if age_n < 3.5:
						var nc: Dictionary = c.duplicate()
						nc["age"] = age_n
						by_id[str(nc.get("id", ""))] = nc
			for r in robots.values():
				if not is_instance_valid(r) or r.team != opp_key:
					continue
				if not r.is_alive:
					by_id.erase(r.robot_id)
					continue
				var rm := GameConfig.godot_to_rm(r.global_position)
				var e_ego_x: float = rm.x if t_key == "red" else (28.0 - rm.x)
				if e_ego_x <= 15.0 and randf() < cov:
					var nx: float = clampf(rm.x + (randf() + randf() + randf() - 1.5) * 1.15 * nstd, 0.5, 27.5)
					var ny: float = clampf(rm.y + (randf() + randf() + randf() - 1.5) * 1.15 * nstd, 0.5, 14.5)
					by_id[r.robot_id] = {
						"id": r.robot_id,
						"archetype": r.archetype,
						"x": nx,
						"y": ny,
						"age": 0.0,
					}
			ts["radar_own_half_contacts"] = by_id.values()

			# Sec 5.7.4 Info Wave ('解析波') decode tick (4 Hz sampling; 4.5s official freshness window)
			var iw_p: float = float(ts.get("info_wave_decode_prob", 0.0))
			if iw_p > 0.0 and randf() < iw_p:
				ts["info_wave_last_t"] = elapsed_s
				ts["info_wave_seq"] = int(ts.get("info_wave_seq", 0)) + 1
		ts["info_wave_sample_accum"] = acc

		var iw_fresh: bool = (elapsed_s - float(ts.get("info_wave_last_t", -99.0))) <= 4.5
		ts["info_wave_fresh"] = iw_fresh
		if iw_fresh:
			var opp_robs := []
			for r in robots.values():
				if is_instance_valid(r) and r.team == opp_key:
					var rm := GameConfig.godot_to_rm(r.global_position)
					opp_robs.append({
						"id": r.robot_id,
						"archetype": r.archetype,
						"alive": r.is_alive,
						"weakened": r.weakened,
						"hp": r.hp,
						"max_hp": r.max_hp,
						"ammo": r.ammo,
						"x": rm.x,
						"y": rm.y,
						"z": rm.z,
					})
			ts["info_wave_snapshot"] = {
				"opp_gold": float(team_state[opp_key].get("gold", 0.0)),
				"opp_robots": opp_robs,
			}
		else:
			ts["info_wave_snapshot"] = {}

# === Official RMUC 2027 V1.0.0 Zone & Fortress Buff Queries ===
func is_fortress_active(team: String) -> bool:
	## Official Sec 5.6.4.9: Fortress buff activates when own Outpost Territory is NOT controlled by own team.
	var own_out_tid := team + "_outpost"
	return str(territories[own_out_tid]["owner"]) != team

func get_fortress_reserve_remaining(team: String) -> float:
	var ts: Dictionary = team_state.get(team, {})
	var base_loss := maxf(0.0, BASE_MAX_HP - float(ts.get("base_min_hp", BASE_MAX_HP)))
	var cap := minf(500.0, 100.0 + floor(base_loss / 15.0))
	var rem := maxf(0.0, cap - float(ts.get("fortress_reserve_used", 0.0)))
	ts["fortress_reserve_ammo"] = rem
	return rem

func consume_fortress_reserve_ammo(team: String, rounds: float = 1.0) -> bool:
	if get_fortress_reserve_remaining(team) < rounds:
		return false
	team_state[team]["fortress_reserve_used"] = float(team_state[team].get("fortress_reserve_used", 0.0)) + rounds
	get_fortress_reserve_remaining(team)
	return true

func get_fortress_cooling_bonus(team: String) -> float:
	## Official Sec 5.6.4.9: extra cooling w = min(75, floor(Delta / 80)) on active own Fortress.
	var base_loss := maxf(0.0, BASE_MAX_HP - float(team_state.get(team, {}).get("base_min_hp", BASE_MAX_HP)))
	return minf(75.0, floor(base_loss / 80.0))

func is_on_fortress_platform(robot: Node, side_team: String) -> bool:
	## Official RMUC 2027 Fortress hex platform: outer radius ~1.216m, crown elevation z=0.15m.
	if not is_instance_valid(robot) or not robot.is_alive or robot.weakened:
		return false
	var fpos := GameConfig.get_node_godot_pos("R_FORTRESS" if side_team == "red" else "B_FORTRESS")
	var horiz := Vector2(robot.global_position.x - fpos.x, robot.global_position.z - fpos.z).length()
	var rm_z := GameConfig.godot_to_rm(robot.global_position).z
	return horiz <= 1.28 and rm_z >= 0.08

func is_at_own_active_fortress(robot: Node) -> bool:
	if not is_instance_valid(robot) or not is_fortress_active(robot.team):
		return false
	return is_on_fortress_platform(robot, robot.team)

func is_at_own_base_buff(robot: Node) -> bool:
	if not is_instance_valid(robot) or not robot.is_alive or robot.weakened:
		return false
	if float(team_state.get(robot.team, {}).get("base_buff_disabled_s", 0.0)) > 0.0:
		return false
	var bpos := GameConfig.get_node_godot_pos("R_BASE" if robot.team == "red" else "B_BASE")
	return Vector2(robot.global_position.x - bpos.x, robot.global_position.z - bpos.z).length() <= 2.3

func is_at_own_vantage(robot: Node) -> bool:
	if not is_instance_valid(robot) or not robot.is_alive or robot.weakened:
		return false
	if GameConfig.godot_to_rm(robot.global_position).z < 0.65:
		return false
	var vpos := GameConfig.get_node_godot_pos("R_VANTAGE" if robot.team == "red" else "B_VANTAGE")
	return Vector2(robot.global_position.x - vpos.x, robot.global_position.z - vpos.z).length() <= 1.65

func is_on_central_highland_deck(robot: Node) -> bool:
	## Allow for the contact margin on the 300 mm CAD deck.
	return is_instance_valid(robot) and GameConfig.godot_to_rm(robot.global_position).z >= GameConfig.Field.DECK_HEIGHT - 0.005

func is_at_central_highland_buff(robot: Node) -> bool:
	## Official Sec 5.6.4.4: 25% defense on Central Highland buff strip (on the deck, <=1.65m, exclusive!).
	if not is_instance_valid(robot) or not robot.is_alive or robot.weakened or not is_on_central_highland_deck(robot):
		return false
	for nid in ["R_CENTRAL_BUFF", "B_CENTRAL_BUFF"]:
		var npos := GameConfig.get_node_godot_pos(nid)
		if Vector2(robot.global_position.x - npos.x, robot.global_position.z - npos.z).length() <= 1.65:
			for other in robots.values():
				if is_instance_valid(other) and other.is_alive and not other.weakened and is_on_central_highland_deck(other) and other.team != robot.team:
					if Vector2(other.global_position.x - npos.x, other.global_position.z - npos.z).length() <= 1.65:
						return false
			return true
	return false

func is_breaching_enemy_fortress(robot: Node) -> bool:
	## Official Sec 5.6.4.9: +100% vuln while continuously holding enemy Fortress after 3min (180s) & enemy Outpost Territory captured.
	if not is_instance_valid(robot) or not robot.is_alive or robot.weakened or elapsed_s < 180.0:
		return false
	var opp := "blue" if robot.team == "red" else "red"
	if bool(team_state[opp].get("base_armor_open", false)):
		return false
	if str(territories[opp + "_outpost"]["owner"]) != robot.team:
		return false
	return is_on_fortress_platform(robot, opp)

func _step_fortress_breach(delta: float) -> void:
	for team in ["red", "blue"]:
		var opp := "blue" if team == "red" else "red"
		var ts: Dictionary = team_state[team]
		if bool(ts.get("base_armor_open", false)):
			continue
		var can_breach := (elapsed_s >= 180.0) and (str(territories[team + "_outpost"]["owner"]) == opp)
		var breaching := false
		if can_breach:
			for r in robots.values():
				if is_instance_valid(r) and r.team == opp and is_on_fortress_platform(r, team):
					breaching = true
					break
		if breaching:
			ts["fortress_breach_retain"] = 0.0
			ts["fortress_breach_progress"] = float(ts.get("fortress_breach_progress", 0.0)) + delta
			if float(ts["fortress_breach_progress"]) >= 10.0:
				ts["fortress_breach_progress"] = 0.0
				ts["fortress_breach_retain"] = 0.0
				ts["base_armor_open"] = true
				var o_lbl := "红方" if opp == "red" else "蓝方"
				var t_lbl := "红方" if team == "red" else "蓝方"
				emit_signal("econ_notice", "", "%s连续占领%s堡垒满10s，永久展开基地护甲!" % [o_lbl, t_lbl], true)
		else:
			# Official RMUC 2027 Sec 5.6.4.9: 3s progress pause/retention on leave/death, then decay at equal rate!
			if float(ts.get("fortress_breach_progress", 0.0)) > 0.0:
				var ret_t: float = float(ts.get("fortress_breach_retain", 0.0)) + delta
				ts["fortress_breach_retain"] = ret_t
				if ret_t > 3.0:
					ts["fortress_breach_progress"] = maxf(0.0, float(ts["fortress_breach_progress"]) - delta)
					if float(ts["fortress_breach_progress"]) <= 0.0:
						ts["fortress_breach_retain"] = 0.0

func is_base_vulnerable(target_team: String) -> bool:
	## Official RMUC 2027 Sec 5.6.1 / 5.7.3:
	## - Base has 100% defense (invulnerable) while own Outpost Territory is fully controlled by own team (unless dart temp-exposed!).
	## - Ground robots can hit Base lower armor once permanently unfolded (10s Fortress breach / HP<4000) OR dart-exposed (30s)!
	var ts: Dictionary = team_state.get(target_team, {})
	if float(ts.get("base_armor_temp_open_s", 0.0)) > 0.0:
		return true
	if str(territories.get(target_team + "_outpost", {}).get("owner", target_team)) == target_team and float(ts.get("outpost_hp", 0.0)) > 0.0:
		return false
	return bool(ts.get("base_armor_open", false))

func is_at_legal_ammo_exchange_zone(robot: Node) -> bool:
	## Official RMUC 2027 Non-Remote Ammo Purchase Zones: OWN_SUPPLY, OWN_BASE, OWN_VANTAGE, or friendly standing OUTPOST (z>=0.30m).
	if not is_instance_valid(robot) or not robot.is_alive:
		return false
	var t: String = robot.team
	var sup_pos := GameConfig.get_node_godot_pos("R_SUPPLY" if t == "red" else "B_SUPPLY")
	if robot.global_position.distance_to(sup_pos) <= 2.4:
		return true
	var base_pos := GameConfig.get_node_godot_pos("R_BASE" if t == "red" else "B_BASE")
	if float(team_state[t].get("base_buff_disabled_s", 0.0)) <= 0.0 and Vector2(robot.global_position.x - base_pos.x, robot.global_position.z - base_pos.z).length() <= 2.6:
		return true
	if is_at_own_vantage(robot):
		return true
	if is_on_central_highland_deck(robot):
		for site_t in ["red", "blue"]:
			if float(team_state[site_t]["outpost_hp"]) > 0.0 and float(team_state[site_t].get("outpost_buff_disabled_s", 0.0)) <= 0.0 and str(team_state[site_t].get("outpost_owner", site_t)) == t:
				var out_pos := GameConfig.get_node_godot_pos("R_OUTPOST" if site_t == "red" else "B_OUTPOST")
				if Vector2(robot.global_position.x - out_pos.x, robot.global_position.z - out_pos.z).length() <= 1.45:
					return true
	return false

func get_buyback_cost(robot: Node = null) -> int:
	## Official RMUC 2027 Table 5-7: ceil(elapsed / 60) * 80 + level * 20 (Sentry = Lv.1, Infantry = actual level)
	var mins := maxi(1, int(ceil(maxf(1.0, elapsed_s) / 60.0)))
	var lv := 1
	if is_instance_valid(robot) and robot.archetype != "tunnel_sentry":
		lv = clampi(int(robot.level), 1, 10)
	return mins * 80 + lv * 20

func get_remote_heal_cost() -> int:
	var mins := maxi(1, int(ceil(maxf(1.0, elapsed_s) / 60.0)))
	return 50 + mins * 20

const REMOTE_ROUNDS := 100
const REMOTE_PRICE := 200

func ammo_room(r: Node) -> int:
	var reserved := REMOTE_ROUNDS if r.ammo_delivery_s > 0 else 0
	return maxi(0, mini(250 - r.ammo - reserved, 1000 - int(team_state[r.team].ammo_17mm_bought)))

func supply_limit(r: Node) -> int:
	if not r.is_alive or r.archetype == "tunnel_sentry" or not is_at_legal_ammo_exchange_zone(r):
		return 0
	var available := mini(ammo_room(r), int(team_state[r.team].gold))
	return available - available % 10

func remote_available(r: Node, action: String) -> bool:
	if not r.is_alive or r.archetype == "tunnel_sentry" or r.weakened or r.time_since_combat < 6.0:
		return false
	var gold := int(team_state[r.team].gold)
	match action:
		"remote_heal":
			return r.hp < r.max_hp and r.remote_heal_cd <= 0 and r.remote_heal_uses < 5 and gold >= get_remote_heal_cost()
		"remote_ammo":
			return r.ammo_delivery_s <= 0 and ammo_room(r) >= REMOTE_ROUNDS and gold >= REMOTE_PRICE
	return false

# Both the host keyboard and remote peers use this path. Recheck quantities,
# life state and zones here because they can change during confirmation.
func operator_action(r: Node, action: String, amount := 0) -> void:
	if not is_authority() or not match_running or not is_instance_valid(r):
		return
	match action:
		"buyback":
			if not r.is_alive:
				try_buyback(r)
		"revive":
			if not r.is_alive and r.respawn_timer <= 0:
				r.respawn_now(false)
		"buy_ammo":
			if amount >= 10 and amount % 10 == 0 and amount <= supply_limit(r):
				try_buy_ammo(r, amount)
			else:
				econ_notice.emit(r.robot_id, "补给条件已变化，请重新选择数量", false)
		"remote_heal", "remote_ammo":
			if not remote_available(r, action):
				econ_notice.emit(r.robot_id, "不满足远程兑换条件", false)
			elif action == "remote_heal":
				try_remote_heal(r)
			else:
				var state: Dictionary = team_state[r.team]
				state.gold -= REMOTE_PRICE
				state.ammo_17mm_bought += REMOTE_ROUNDS
				r.ammo_delivery_s = 6.0
				econ_notice.emit(r.robot_id, "购买成功，6 秒后补给 100 发 17mm 弹丸", true)
		"rune":
			if can_open_rune(r):
				rune_state[r.team]["operator_until"] = elapsed_s + 20.0
				econ_notice.emit(r.robot_id, "能量机关已开启，请在 20 秒内击打亮起的扇叶", true)

func try_buy_ammo(robot: Node, want_amount: int = 100) -> bool:
	if not is_authority() or not is_instance_valid(robot):
		return false
	var t: String = robot.team
	if not team_state.has(t):
		return false
	if robot.archetype == "tunnel_sentry":
		emit_signal("econ_notice", robot.robot_id, "哨兵使用免费允许发弹量(每分钟+100，补给区领取)，无需金币买弹", false)
		return false
	if not is_at_legal_ammo_exchange_zone(robot):
		emit_signal("econ_notice", robot.robot_id, "请前往己方补给区/基地/友方前哨站/制高点买弹", false)
		return false
	var ammo_cap := 250 - (REMOTE_ROUNDS if robot.ammo_delivery_s > 0 else 0)
	var need := ammo_cap - int(robot.ammo)
	if need <= 0:
		emit_signal("econ_notice", robot.robot_id, "弹舱已满 (%d/%d)" % [int(robot.ammo), ammo_cap], false)
		return false
	var bought_so_far: int = int(team_state[t].get("ammo_17mm_bought", 0))
	var team_cap_rem: int = maxi(0, 1000 - bought_so_far)
	if team_cap_rem < 10:
		emit_signal("econ_notice", robot.robot_id, "全队本局 17mm 买弹已达官方上限 (1000发)", false)
		return false
	var avail_gold := int(floor(float(team_state[t]["gold"])))
	var buy_n := mini(team_cap_rem, mini(want_amount, mini(need, avail_gold)))
	if buy_n < 10:
		emit_signal("econ_notice", robot.robot_id, "金币不足，无法买弹 (当前 %d 金币)" % avail_gold, false)
		return false
	team_state[t]["gold"] = maxf(0.0, float(team_state[t]["gold"]) - float(buy_n))
	team_state[t]["ammo_17mm_bought"] = bought_so_far + buy_n
	robot.ammo = int(robot.ammo) + buy_n
	emit_signal("econ_notice", robot.robot_id, "购买 +%d 发 17mm 弹丸 (-%d 金币, 队余上限 %d)" % [buy_n, buy_n, 1000 - (bought_so_far + buy_n)], true)
	return true

func try_buyback(robot: Node) -> bool:
	if not is_authority() or not is_instance_valid(robot):
		return false
	if robot.is_alive:
		emit_signal("econ_notice", robot.robot_id, "车辆存活中，无需买活", false)
		return false
	# Give deaths a clear visual pause before RL AI triggers instant gold buyback
	if robot.control_mode == "rl_ai" and float(robot.dead_elapsed) < 2.5:
		return false
	var t: String = robot.team
	var cost := get_buyback_cost(robot)
	var avail_gold := float(team_state[t]["gold"])
	if avail_gold < float(cost):
		emit_signal("econ_notice", robot.robot_id, "金币不足，买活需 %d 金币 (当前 %d)" % [cost, int(avail_gold)], false)
		return false
	team_state[t]["gold"] = maxf(0.0, avail_gold - float(cost))
	robot.respawn_now(true)
	var side_lbl := "红方" if t == "red" else "蓝方"
	emit_signal("econ_notice", "", "[%s] %s 消耗 %d 金币原地买活! (3s无敌禁开火)" % [side_lbl, robot.robot_id, cost], true)
	return true

func try_remote_heal(robot: Node) -> bool:
	if not is_authority() or not is_instance_valid(robot):
		return false
	if not robot.is_alive:
		emit_signal("econ_notice", robot.robot_id, "车辆已阵亡，请按 F1 立即复活", false)
		return false
	if robot.weakened:
		emit_signal("econ_notice", robot.robot_id, "虚弱状态下无法远程补血，请先回点解除虚弱", false)
		return false
	if float(robot.time_since_combat) < 6.0:
		emit_signal("econ_notice", robot.robot_id, "需脱战 6s 后才可远程补血 (还差 %.1fs)" % (6.0 - float(robot.time_since_combat)), false)
		return false
	if robot.hp >= robot.max_hp - 1.0:
		emit_signal("econ_notice", robot.robot_id, "生命值已满，无需补血", false)
		return false
	if robot.remote_heal_uses >= 5:
		emit_signal("econ_notice", robot.robot_id, "本局远程补血次数已用完 (5/5)", false)
		return false
	if robot.remote_heal_cd > 0.0:
		emit_signal("econ_notice", robot.robot_id, "远程补血冷却中 (%.1fs)" % robot.remote_heal_cd, false)
		return false
	var t: String = robot.team
	var cost := get_remote_heal_cost()
	var avail_gold := float(team_state[t]["gold"])
	if avail_gold < float(cost):
		emit_signal("econ_notice", robot.robot_id, "金币不足，远程补血需 %d 金币 (当前 %d)" % [cost, int(avail_gold)], false)
		return false
	team_state[t]["gold"] = maxf(0.0, avail_gold - float(cost))
	var lam := get_logistics_lambda(t)
	var heal_amt: float = float(robot.max_hp) * 0.60 * lam
	robot.hp = minf(float(robot.max_hp), float(robot.hp) + heal_amt)
	robot.remote_heal_cd = 30.0
	robot.remote_heal_uses += 1
	emit_signal("econ_notice", robot.robot_id, "远程补血 +%d HP (λ=%.2f, -%d 金币，剩余 %d 次)" % [int(heal_amt), lam, cost, 5 - robot.remote_heal_uses], true)
	return true

func _step_supply_and_outpost_heal(delta: float) -> void:
	for r in robots.values():
		if not is_instance_valid(r) or not r.is_alive:
			continue
		var t: String = r.team
		var lam := get_logistics_lambda(t)
		var sup_pos := GameConfig.get_node_godot_pos("R_SUPPLY" if t == "red" else "B_SUPPLY")
		var base_pos := GameConfig.get_node_godot_pos("R_BASE" if t == "red" else "B_BASE")
		var at_sup: bool = r.global_position.distance_to(sup_pos) <= 2.4
		var at_base: bool = Vector2(r.global_position.x - base_pos.x, r.global_position.z - base_pos.z).length() <= 2.3
		var at_friendly_outpost := false
		# Strict Central Highland on-deck check (y >= 0.30m, horizontal <= 1.45m) so robots below the cliff NEVER soak Outpost heal/cure!
		if is_on_central_highland_deck(r):
			for site_t in ["red", "blue"]:
				if float(team_state[site_t]["outpost_hp"]) > 0.0 and str(team_state[site_t].get("outpost_owner", site_t)) == t:
					var out_pos := GameConfig.get_node_godot_pos("R_OUTPOST" if site_t == "red" else "B_OUTPOST")
					if Vector2(r.global_position.x - out_pos.x, r.global_position.z - out_pos.z).length() <= 1.45:
						at_friendly_outpost = true
						break

		# Official RMUC 2027 Sec 5.3.2: Weakened cured upon reaching OWN_SUPPLY, OWN_BASE, or friendly standing OUTPOST!
		if r.weakened and (at_sup or at_base or at_friendly_outpost):
			r.weakened = false
			r.invuln_timer = minf(r.invuln_timer, maxf(0.0, 10.0 - r.weakened_invuln_elapsed))
			var cure_loc := "补给区" if at_sup else ("基地" if at_base else "友方前哨站")
			emit_signal("econ_notice", r.robot_id, "已在%s解除虚弱状态！" % cure_loc, true)

		# Official RMUC 2027 Sec 5.4.2: Sentry accrues +100 free allowable ammo per minute claimable at OWN_SUPPLY (Infantry MUST buy with gold!)
		if r.archetype == "tunnel_sentry":
			var expected_grants := int(elapsed_s / 60.0)
			if expected_grants > int(r.sentry_free_ammo_grants):
				r.sentry_free_ammo_bank += float(expected_grants - int(r.sentry_free_ammo_grants)) * 100.0
				r.sentry_free_ammo_grants = expected_grants

		var sup_rate := 0.25 if (elapsed_s >= 240.0 and float(r.time_since_combat) >= 6.0) else 0.10
		if at_sup:
			r.hp = minf(r.max_hp, r.hp + r.max_hp * sup_rate * lam * delta)
			if r.archetype == "tunnel_sentry" and float(r.sentry_free_ammo_bank) >= 1.0 and int(r.ammo) < 500:
				var claim := mini(int(floor(float(r.sentry_free_ammo_bank))), 500 - int(r.ammo))
				if claim > 0:
					r.ammo = int(r.ammo) + claim
					r.sentry_free_ammo_bank -= float(claim)
					emit_signal("econ_notice", r.robot_id, "哨兵在补给区领取 +%d 发免费允许发弹量" % claim, true)
		elif at_friendly_outpost:
			# Official RMUC 2027 FAQ & Sec 5.7.3: uncontested fully-controlled own Outpost heals unless dart-disabled for 30s!
			var own_out_ter: Dictionary = territories[t + "_outpost"]
			if float(team_state[t].get("outpost_buff_disabled_s", 0.0)) <= 0.0 and str(own_out_ter.get("owner", "")) == t and not bool(own_out_ter.get("contested", false)):
				r.hp = minf(r.max_hp, r.hp + r.max_hp * (sup_rate * 0.50) * lam * delta)

func _step_territories(delta: float) -> void:
	for tid in territories.keys():
		var ter: Dictionary = territories[tid]
		var red_in := false
		var blue_in := false
		for nid in ter["nodes"]:
			var npos := GameConfig.get_node_godot_pos(nid)
			var n_rm_z: float = GameConfig.godot_to_rm(npos).z
			var needs_highland: bool = n_rm_z >= GameConfig.Field.DECK_HEIGHT - 0.005
			var node_rad: float = 1.45 if nid.ends_with("_OUTPOST") else (1.65 if nid.ends_with("_CENTRAL_BUFF") else (1.28 if nid.ends_with("_FORTRESS") else 2.2))
			for r in robots.values():
				if not is_instance_valid(r) or not r.is_alive or r.weakened:
					continue
				var r_rm_z: float = GameConfig.godot_to_rm(r.global_position).z
				if needs_highland and r_rm_z < GameConfig.Field.DECK_HEIGHT - 0.005:
					continue
				if nid.ends_with("_FORTRESS") and r_rm_z < 0.08:
					continue
				if absf(r_rm_z - n_rm_z) > 0.20:
					continue
				if Vector2(r.global_position.x - npos.x, r.global_position.z - npos.z).length() <= node_rad:
					if r.team == "red": red_in = true
					else: blue_in = true
		var owner: String = ter["owner"]
		if red_in and blue_in:
			ter["contested"] = true
			continue # Contested -> pause
		ter["contested"] = false
		var sole_team := "red" if red_in else ("blue" if blue_in else "")
		var enemy_in := (sole_team != "" and sole_team != owner)
		var attacker := ("blue" if owner == "red" else "red")
		var home_team := ("red" if tid.begins_with("red_") else "blue")

		# Official RMUC 2027 Sec 5.6.1 / 5.6.2 Territory Tug-of-War & Outpost Rebuild:
		# - Outpost Territories (OUTPOST + CENTRAL_BUFF) are ALWAYS contestable for +1 ctrl/s tug-of-war!
		# - Base Territories (BASE + FORTRESS, +3 ctrl/s) unlock only after enemy Outpost is lost/destroyed AND enemy Outpost Territory flipped!
		var capture_locked := false
		if tid.ends_with("_base") and attacker != home_team:
			var home_out_tid := home_team + "_outpost"
			var home_outpost_standing := float(team_state[home_team]["outpost_hp"]) > 0.0 and str(team_state[home_team].get("outpost_owner", home_team)) == home_team
			if home_outpost_standing or territories[home_out_tid]["owner"] == home_team:
				capture_locked = true

		if enemy_in and not capture_locked:
			ter["progress"] = float(ter["progress"]) + delta
			ter["rebuild_progress"] = maxf(0.0, float(ter["rebuild_progress"]) - delta)
			if float(ter["progress"]) >= 5.0:
				ter["owner"] = attacker
				ter["progress"] = 0.0
				ter["rebuild_progress"] = 0.0
				# Official RMUC 2027: capturing enemy Outpost Territory flips TERRITORY control (+1 ctrl/s & unlocks Base Territory),
				# NEVER turning enemy's Outpost into attacker's color! Only home_team reclaiming its own Outpost Territory rebuilds its own Outpost!
				if tid.ends_with("_outpost") and attacker == home_team and float(team_state[home_team]["outpost_hp"]) <= 0.0:
					team_state[home_team]["outpost_hp"] = 500.0
					team_state[home_team]["outpost_owner"] = home_team
					var h_lbl := "红方" if home_team == "red" else "蓝方"
					emit_signal("econ_notice", "", "%s夺回领地并重建了己方前哨站 (500 HP)!" % h_lbl, true)
		else:
			# Official RMUC 2027 Sec 5.6.2: equal-rate progress decay on leave (never instant reset to 0!)
			ter["progress"] = maxf(0.0, float(ter["progress"]) - delta)
			# Only home_team can rebuild its own destroyed Outpost at 500 HP by holding its own Outpost Territory continuously for 5s!
			if tid.ends_with("_outpost") and owner == home_team and float(team_state[home_team]["outpost_hp"]) <= 0.0 and sole_team == home_team:
				ter["rebuild_progress"] = float(ter["rebuild_progress"]) + delta
				if float(ter["rebuild_progress"]) >= 5.0:
					ter["rebuild_progress"] = 0.0
					team_state[home_team]["outpost_hp"] = 500.0
					team_state[home_team]["outpost_owner"] = home_team
					var o_lbl := "红方" if home_team == "red" else "蓝方"
					emit_signal("econ_notice", "", "%s成功重建己方前哨站 (500 HP)!" % o_lbl, true)
			else:
				ter["rebuild_progress"] = maxf(0.0, float(ter["rebuild_progress"]) - delta)

	# Control points: +1/s for both Outpost Territories, +3/s for both Base Territories
	if territories["red_outpost"]["owner"] == "red" and territories["blue_outpost"]["owner"] == "red":
		team_state["red"]["control"] += 1.0 * delta
	elif territories["red_outpost"]["owner"] == "blue" and territories["blue_outpost"]["owner"] == "blue":
		team_state["blue"]["control"] += 1.0 * delta

	if territories["red_base"]["owner"] == "red" and territories["blue_base"]["owner"] == "red":
		team_state["red"]["control"] += 3.0 * delta
	elif territories["red_base"]["owner"] == "blue" and territories["blue_base"]["owner"] == "blue":
		team_state["blue"]["control"] += 3.0 * delta

func _finish_match_by_ko(win_team: String, reason: String) -> void:
	if match_finished:
		return
	match_running = false
	match_finished = true
	winner_team = win_team
	end_reason = reason
	var w_lbl := "红方胜利" if win_team == "red" else "蓝方胜利"
	emit_signal("econ_notice", "", "比赛结束！%s (%s)" % [w_lbl, reason], true)

func _get_team_alive_robot_hp(t_key: String) -> float:
	var s := 0.0
	for r in robots.values():
		if is_instance_valid(r) and r.team == t_key and r.is_alive:
			s += float(r.hp)
	return s

func _finish_match_by_timeout() -> void:
	if match_finished:
		return
	match_running = false
	match_finished = true
	var r_base := float(team_state["red"].get("base_hp", 0.0))
	var b_base := float(team_state["blue"].get("base_hp", 0.0))
	var r_ctrl := float(team_state["red"].get("control", 0.0))
	var b_ctrl := float(team_state["blue"].get("control", 0.0))
	var r_out := float(team_state["red"].get("outpost_hp", 0.0))
	var b_out := float(team_state["blue"].get("outpost_hp", 0.0))
	var r_dmg := float(team_state["red"].get("total_damage", 0.0))
	var b_dmg := float(team_state["blue"].get("total_damage", 0.0))
	var r_rhp := _get_team_alive_robot_hp("red")
	var b_rhp := _get_team_alive_robot_hp("blue")
	# Official RMUC 2027 Timeout Victory & Tie-Breaker Hierarchy:
	# 1) Control Points -> 2) Remaining Base HP -> 3) Remaining Outpost HP -> 4) Total Team Attack Damage -> 5) Remaining Robot HP -> Draw
	if absf(r_ctrl - b_ctrl) > 1.0:
		winner_team = "red" if r_ctrl > b_ctrl else "blue"
		end_reason = "时间到 · 控制区占点积分领先 (%d vs %d)" % [int(round(r_ctrl)), int(round(b_ctrl))]
	elif absf(r_base - b_base) > 0.5:
		winner_team = "red" if r_base > b_base else "blue"
		end_reason = "时间到 · 基地剩余血量领先 (%d vs %d)" % [int(round(r_base)), int(round(b_base))]
	elif absf(r_out - b_out) > 0.5:
		winner_team = "red" if r_out > b_out else "blue"
		end_reason = "时间到 · 前哨站剩余血量领先 (%d vs %d)" % [int(round(r_out)), int(round(b_out))]
	elif absf(r_dmg - b_dmg) > 0.5:
		winner_team = "red" if r_dmg > b_dmg else "blue"
		end_reason = "时间到 · 全队累计总伤害领先 (%d vs %d)" % [int(round(r_dmg)), int(round(b_dmg))]
	elif absf(r_rhp - b_rhp) > 0.5:
		winner_team = "red" if r_rhp > b_rhp else "blue"
		end_reason = "时间到 · 场上存活总血量领先 (%d vs %d)" % [int(round(r_rhp)), int(round(b_rhp))]
	else:
		winner_team = "draw"
		end_reason = "时间到 · 全部赛事指标完全持平 (平局)"
	var w_lbl := "红方胜利" if winner_team == "red" else ("蓝方胜利" if winner_team == "blue" else "平局")
	emit_signal("econ_notice", "", "比赛结束！%s (%s)" % [w_lbl, end_reason], true)

func apply_armor_hit(target_owner: String, target_team: String, target_type: String, _plate_idx: int, raw_damage: float, attacker_id: String) -> void:
	if not is_authority() or match_finished:
		return
	var attacker: Node = robots.get(attacker_id, null)
	var atk_team := ""
	if is_instance_valid(attacker):
		atk_team = str(attacker.team)
	elif target_team in ["red", "blue"]:
		atk_team = "blue" if target_team == "red" else "red"
	var dealt_dmg: float = 0.0
	var eff_raw_damage: float = raw_damage * (get_rune_atk_mult(atk_team) if atk_team in ["red", "blue"] else 1.0)
	match target_type:
		"robot":
			if robots.has(target_owner) and is_instance_valid(robots[target_owner]):
				var tgt_r: Node = robots[target_owner]
				var was_alive: bool = tgt_r.is_alive
				var hp_before: float = tgt_r.hp
				tgt_r.apply_damage(eff_raw_damage)
				var actual_dmg: float = maxf(0.0, hp_before - tgt_r.hp)
				dealt_dmg = actual_dmg
				if atk_team in ["red", "blue"] and actual_dmg > 0.0:
					team_state[atk_team]["robot_damage"] = float(team_state[atk_team].get("robot_damage", 0.0)) + actual_dmg
				if was_alive and not tgt_r.is_alive and atk_team in ["red", "blue"]:
					team_state[atk_team]["kills"] = int(team_state[atk_team].get("kills", 0)) + 1
				if is_instance_valid(attacker) and attacker.archetype != "tunnel_sentry" and attacker.has_method("grant_xp"):
					if actual_dmg > 0.0:
						attacker.grant_xp(actual_dmg * 4.0)
					if was_alive and not tgt_r.is_alive:
						var lv_diff: float = maxf(0.0, float(int(tgt_r.level) - int(attacker.level)))
						attacker.grant_xp(50.0 * (1.0 + 0.2 * lv_diff))
		"outpost":
			var site_t := "red" if target_owner.begins_with("red") else ("blue" if target_owner.begins_with("blue") else target_team)
			var ohp0: float = float(team_state[site_t]["outpost_hp"])
			if ohp0 <= 0.0:
				return
			# Official RMUC 2027: 17mm deals 10 HP base damage; Tech Core Lv.3/4 grants 25%/50% building defense!
			var out_def_mult: float = 1.0 - get_tech_core_def_bonus(site_t)
			var out_dmg := raw_damage * out_def_mult
			var ohp1: float = maxf(0.0, ohp0 - out_dmg)
			team_state[site_t]["outpost_hp"] = ohp1
			dealt_dmg = maxf(0.0, ohp0 - ohp1)
			if ohp1 <= 0.0:
				team_state[site_t]["outpost_ever_destroyed"] = true
			if is_instance_valid(attacker) and attacker.archetype != "tunnel_sentry" and attacker.has_method("grant_xp") and dealt_dmg > 0.0:
				attacker.grant_xp(dealt_dmg * 2.0)
		"base":
			# Official RMUC 2027 Real-Field Rule: Ground robots can ONLY hit lower Base armor once vulnerable!
			if not is_base_vulnerable(target_team):
				return
			# Official RMUC 2027: Tech Core Lv.3/4 applies 25%/50% defense to Base; open armor adds 1.25x vuln when permanently breached
			var tc_def: float = get_tech_core_def_bonus(target_team)
			var open_mult := 1.25 if bool(team_state[target_team].get("base_armor_open", false)) else 1.0
			var dmg_mult := maxf(0.25, open_mult * (1.0 - tc_def))
			var bhp0: float = float(team_state[target_team]["base_hp"])
			if bhp0 <= 0.0:
				return
			var next_hp := maxf(0.0, bhp0 - raw_damage * dmg_mult)
			team_state[target_team]["base_hp"] = next_hp
			team_state[target_team]["base_min_hp"] = minf(float(team_state[target_team].get("base_min_hp", BASE_MAX_HP)), next_hp)
			dealt_dmg = maxf(0.0, bhp0 - next_hp)
			if is_instance_valid(attacker) and attacker.archetype != "tunnel_sentry" and attacker.has_method("grant_xp") and dealt_dmg > 0.0:
				attacker.grant_xp(dealt_dmg * 0.5)
			if next_hp <= 4000.0:
				team_state[target_team]["base_armor_open"] = true
			get_fortress_reserve_remaining(target_team)
			if next_hp <= 0.0:
				var win_t := "blue" if target_team == "red" else "red"
				var lose_lbl := "红方" if target_team == "red" else "蓝方"
				_finish_match_by_ko(win_t, "击毁%s基地" % lose_lbl)
	if dealt_dmg > 0.0:
		if atk_team in ["red", "blue"]:
			team_state[atk_team]["total_damage"] = float(team_state[atk_team].get("total_damage", 0.0)) + dealt_dmg
		emit_signal("hit_event", target_owner, attacker_id, dealt_dmg, target_type)

func serialize_match_state() -> Dictionary:
	return {
		"elapsed_s": elapsed_s,
		"running": match_running,
		"finished": match_finished,
		"winner_team": winner_team,
		"end_reason": end_reason,
		"teams": team_state.duplicate(true),
		"runes": rune_state.duplicate(true),
		"territories": {
			"red_outpost": territories["red_outpost"]["owner"],
			"blue_outpost": territories["blue_outpost"]["owner"],
			"red_base": territories["red_base"]["owner"],
			"blue_base": territories["blue_base"]["owner"],
		},
		"territory_details": {
			"red_outpost": {"owner": territories["red_outpost"]["owner"], "progress": territories["red_outpost"]["progress"], "contested": territories["red_outpost"]["contested"]},
			"blue_outpost": {"owner": territories["blue_outpost"]["owner"], "progress": territories["blue_outpost"]["progress"], "contested": territories["blue_outpost"]["contested"]},
			"red_base": {"owner": territories["red_base"]["owner"], "progress": territories["red_base"]["progress"], "contested": territories["red_base"]["contested"]},
			"blue_base": {"owner": territories["blue_base"]["owner"], "progress": territories["blue_base"]["progress"], "contested": territories["blue_base"]["contested"]},
		},
	}

func apply_network_match_state(d: Dictionary) -> void:
	elapsed_s = float(d.get("elapsed_s", elapsed_s))
	match_running = bool(d.get("running", match_running))
	match_finished = bool(d.get("finished", match_finished))
	winner_team = str(d.get("winner_team", winner_team))
	end_reason = str(d.get("end_reason", end_reason))
	if d.has("teams"):
		team_state = d["teams"]
	if d.has("runes"):
		rune_state = d["runes"]
	if d.has("territories"):
		for k in d["territories"].keys():
			if territories.has(k):
				territories[k]["owner"] = d["territories"][k]
