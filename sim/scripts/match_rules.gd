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
var dart_control_mode: String = "auto" # "auto" | "referee" | "off"
var radar_control_mode: String = "auto" # "auto" | "referee" | "off"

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
		"gold": 800.0, "control": 0.0, "ammo_17mm_bought": 0, "ammo_42mm_bought": 0,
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
		"radar_vuln_enabled": true,
		"radar_mark_prog": 0.0, "radar_dbl_charges": 0, "radar_dbl_total_earned": 0,
		"radar_dbl_active_s": 0.0,
		"dart_enabled": true, "dart_accuracy": randf_range(0.32, 0.52),
		"dart_ammo_rem": 4, "dart_cur_win": -1,
		# Fully open times include the seven-second gate travel. Virtual commander
		# schedules one opening after each grant at seconds 30 and 240.
		"dart_win_start": [randf_range(37.0, 95.0), randf_range(247.0, 285.0)],
		"dart_target": "fixed", "dart_basic_hits": 0, "dart_base_hits": 0,
		"dart_detector_until": 0.0, "dart_next_hit_s": 0.0, "dart_blind_s": 0.0,
		"jam_until": 0.0,
		"dart_win_dur": 30.0, "dart_salvo_fired": 0, "dart_fire_cd": 0.0,
		"recent_dart_hit_s": 0.0,
	}

var team_state := {"red": _make_default_team_state("red"), "blue": _make_default_team_state("blue")}

const Contacts = preload("res://scripts/field_contacts.gd")
const Armor = preload("res://scripts/armor_referee.gd")
var armor := Armor.new()
var contacts := Contacts.new()
var _breaches := {}
var _territory_time := 0.0
var rotor_sign := 1.0

var territories := {
	"red_outpost": {"owner": "red", "progress": 0.0, "temporary": false, "rebuild_progress": 0.0, "contested": false, "contester": "", "nodes": ["R_OUTPOST", "R_CENTRAL_BUFF"]},
	"blue_outpost": {"owner": "blue", "progress": 0.0, "temporary": false, "rebuild_progress": 0.0, "contested": false, "contester": "", "nodes": ["B_OUTPOST", "B_CENTRAL_BUFF"]},
	"red_base": {"owner": "red", "progress": 0.0, "temporary": false, "rebuild_progress": 0.0, "contested": false, "contester": "", "nodes": ["R_BASE", "R_FORTRESS"]},
	"blue_base": {"owner": "blue", "progress": 0.0, "temporary": false, "rebuild_progress": 0.0, "contested": false, "contester": "", "nodes": ["B_BASE", "B_FORTRESS"]},
}

const Rune = preload("res://scripts/rune_mechanism.gd")
var rune := Rune.new()
var rune_state: Dictionary:
	get: return rune.teams
var rune_rotor: Node3D

func _ready() -> void:
	rune.large_activated.connect(_share_rune_xp)

func register_rune_mechanism(rotor: Node3D) -> void:
	rune_rotor = rotor
	_place_rotor()

func _place_rotor() -> void:
	if is_instance_valid(rune_rotor):
		rune_rotor.rotation.z = rune.shaft.angle

func get_active_rune_target(team: String, origin := Vector3.ZERO, speed := 0.0) -> Dictionary:
	if not is_instance_valid(rune_rotor) or not operator_rune_open(team):
		return {"valid": false}
	var blades: Array = rune_rotor.get_meta(team + "_blades")
	for idx in rune_state[team].targets:
		var root: Node3D = blades[idx].root
		var pos := root.global_position
		if speed > 0.0:
			var normal := root.global_basis.z.normalized()
			if normal.dot((origin - pos).normalized()) * speed <= Rune.MIN_NORMAL_SPEED:
				continue
			var query := PhysicsRayQueryParameters3D.create(origin, pos, 1)
			if not root.get_world_3d().direct_space_state.intersect_ray(query).is_empty():
				continue
		return {"valid": true, "pos": pos, "blade_idx": idx}
	return {"valid": false}

func apply_rune_blade_hit(team: String, idx: int, shooter_id: String, radius_m: float) -> bool:
	var shooter: Node = robots.get(shooter_id)
	if not is_authority() or not match_running or not is_instance_valid(shooter) or shooter.team != team:
		return false
	return rune.hit(team, idx, radius_m)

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
	dart_control_mode = "auto"
	radar_control_mode = "auto"
	team_state = {
		"red": _make_default_team_state("red"),
		"blue": _make_default_team_state("blue"),
	}
	territories["red_outpost"]["owner"] = "red"
	territories["blue_outpost"]["owner"] = "blue"
	territories["red_base"]["owner"] = "red"
	territories["blue_base"]["owner"] = "blue"
	armor = Armor.new()
	contacts = Contacts.new()
	_breaches.clear()
	_territory_time = 0.0
	rotor_sign = -1.0 if randf() < 0.5 else 1.0
	for r in robots.values():
		if is_instance_valid(r):
			r.cards = r.TerrainCards.new()
			r.clear_crossings()
	for k in territories.keys():
		territories[k]["temporary"] = false
		territories[k]["progress"] = 0.0
		territories[k]["rebuild_progress"] = 0.0
		territories[k]["contested"] = false
		territories[k]["contester"] = ""
	rune.reset()
	_place_rotor()

func register_robot(robot: Node) -> void:
	robots[robot.robot_id] = robot
	robot.cards = robot.TerrainCards.new()
	robot.clear_crossings()

func unregister_robot(robot_id: String) -> void:
	contacts.forget(robot_id)
	_breaches.erase(robot_id)
	robots.erase(robot_id)

func clear_robots() -> void:
	contacts = Contacts.new()
	_breaches.clear()
	robots.clear()

func get_all_robots() -> Array:
	return robots.values()

func get_base_hp(team: String) -> float:
	return float(team_state.get(team, {}).get("base_hp", BASE_MAX_HP))

func get_logistics_lambda(team: String) -> float:
	var dmg := BASE_MAX_HP - get_base_hp(team)
	return clampf(1.0 - dmg / 20000.0, 0.5, 1.0)

func _physics_process(delta: float) -> void:
	if not match_running:
		return
	if not is_authority():
		rune.advance_shaft(delta)
		_place_rotor()
		return

	delta = minf(delta, duration_s - elapsed_s)
	elapsed_s += delta

	# Periodic gold grants: +100/min for minutes 1..5, +300 at minute 6
	var cur_min := floori((elapsed_s + 0.000001) / 60.0)
	if cur_min > last_periodic_min and cur_min <= 6:
		last_periodic_min = cur_min
		var grant := 300.0 if cur_min == 6 else 100.0
		team_state["red"]["gold"] += grant
		team_state["blue"]["gold"] += grant

	_step_virtual_heavy_tech_core(delta)
	_step_radar_and_info_wave(delta)
	_step_radar_vuln_and_darts(delta)
	if match_finished:
		return
	_step_energy_mechanism()
	_step_territories(delta)
	_step_supply_and_outpost_heal(delta)
	_step_fortress_breach(delta)
	_step_assembly_penalties(delta)
	if elapsed_s >= duration_s - 0.000001:
		_finish_match_by_timeout()

func _step_assembly_penalties(delta: float) -> void:
	var roster := robots.values()
	# Advance everyone first, so a two-second team penalty always starts
	# on the same tick regardless of registration order.
	for r in roster:
		if is_instance_valid(r):
			r.penalty.tick(delta)
	for r in roster:
		if is_instance_valid(r) and r.penalty.check_entry(r, delta):
			r.penalty.issue_card(r, roster, elapsed_s)
			var result := "红牌罚下" if r.penalty.ejected else "黄牌 %d/3" % r.penalty.yellow_cards
			emit_signal("econ_notice", "", "%s 滞留对方装配区，%s" % [r.robot_id, result], false)

func operator_rune_open(team: String) -> bool:
	return match_running and rune_state[team].operator_until > elapsed_s

func can_open_rune(robot: Node) -> bool:
	if is_instance_valid(robot) and robot.archetype == "hero":
		return false
	# The simulator maps both infantry F and the sentry's serial request to this action.
	return match_running and is_instance_valid(robot) and robot.is_alive and rune.can_start(robot.team)

func get_rune_atk_mult(team: String) -> float:
	return 1.0 if buffs_suspended(team) else rune_state[team].attack

func get_rune_def_bonus(team: String) -> float:
	return 0.0 if buffs_suspended(team) else rune_state[team].defense

func get_rune_cooling_mult(team: String) -> float:
	return 1.0 if buffs_suspended(team) else rune_state[team].cooling

func take_rune_extra_xp(team: String, amount: float) -> float:
	if buffs_suspended(team):
		return 0.0
	var s: Dictionary = rune_state[team]
	var extra := minf(amount, s.extra_xp)
	s.extra_xp -= extra
	return extra

func _share_rune_xp(team: String) -> void:
	_share_infantry_xp(team, 750.0)

func _share_infantry_xp(team: String, amount: float) -> void:
	var infantry := []
	for r in robots.values():
		if is_instance_valid(r) and r.is_alive and r.team == team and r.archetype != "tunnel_sentry":
			infantry.append(r)
	for r in infantry:
		r.grant_xp(amount / infantry.size())

func _step_energy_mechanism() -> void:
	rune.advance(elapsed_s)
	_place_rotor()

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
	for ts in team_state.values():
		for key in ["radar_dbl_active_s", "recent_dart_hit_s", "dart_blind_s", "outpost_buff_disabled_s", "base_buff_disabled_s"]:
			ts[key] = maxf(0.0, ts[key] - delta)
	for team in ["red", "blue"]:
		var ts: Dictionary = team_state[team]
		var marked := false
		for r in robots.values():
			if not is_instance_valid(r) or not r.is_alive or r.team == team:
				continue
			r.radar_silence += delta
			while r.radar_silence >= 0.5:
				r.radar_silence -= 0.5
				r.update_mark(INF)
			if r.radar_progress >= 100.0:
				marked = true
		# A second with multiple marked opponents counts only once.
		if radar_control_mode == "auto" and ts.radar_on and ts.radar_vuln_enabled and marked:
			if ts.radar_dbl_total_earned < 2:
				ts.radar_mark_prog += delta
				if ts.radar_mark_prog >= 60.0 - 0.000001:
					ts.radar_mark_prog = 0.0
					ts.radar_dbl_charges += 1
					ts.radar_dbl_total_earned += 1
			if ts.radar_dbl_charges > 0 and ts.radar_dbl_active_s <= 0.000001:
				ts.radar_dbl_charges -= 1
				ts.radar_dbl_active_s = 30.0
				econ_notice.emit("", "%s 方雷达标记易伤翻倍 30 秒" % team, true)
		if dart_control_mode == "auto" and ts.dart_enabled and ts.dart_ammo_rem > 0:
			_step_virtual_darts(team, delta)

func _step_virtual_darts(team: String, delta: float) -> void:
	var ts: Dictionary = team_state[team]
	var enemy := "blue" if team == "red" else "red"
	var other: Dictionary = team_state[enemy]
	for i in ts.dart_win_start.size():
		var start: float = ts.dart_win_start[i]
		if start < (37.0 if i == 0 else maxf(247.0, ts.dart_win_start[0] + ts.dart_win_dur + 15.0 + 7.0)):
			continue
		if elapsed_s < start or elapsed_s >= start + ts.dart_win_dur:
			continue
		if i != ts.dart_cur_win:
			ts.dart_cur_win = i
			ts.dart_salvo_fired = 0
			ts.dart_fire_cd = randf_range(2.0, 3.8)
			ts.dart_next_hit_s = 0.0
			ts.dart_detector_until = start + 40.0
			ts.dart_aim_post = other.outpost_hp > 0 and other.outpost_owner == enemy
		# A two-shot first salvo is a virtual commander decision.
		if i == 0 and ts.dart_salvo_fired >= 2:
			return
		ts.dart_fire_cd -= delta
		if ts.dart_fire_cd > 0.0:
			return
		ts.dart_fire_cd = randf_range(2.2, 3.6)
		ts.dart_salvo_fired += 1
		ts.dart_ammo_rem -= 1
		var target: String = "outpost" if ts.get("dart_aim_post", other.outpost_hp > 0 and other.outpost_owner == enemy) else ts.dart_target
		if ts.dart_detector_until <= 0:
			ts.dart_detector_until = start + 40.0
		if randf() < ts.dart_accuracy and elapsed_s < ts.dart_detector_until and elapsed_s >= ts.dart_next_hit_s:
			if dart_hit(team, target):
				ts.dart_next_hit_s = elapsed_s + 2.0
				ts.dart_aim_post = false
		return

# §5.7.3. Model a confirmed hit separately from the virtual launch policy.
func dart_hit(team: String, target: String) -> bool:
	const DAMAGE := {"outpost": 1000, "fixed": 200, "random_fixed": 300, "moving": 800, "terminal": 1250}
	const REWARD := {"fixed": 200, "random_fixed": 600, "moving": 2500, "terminal": 2500}
	if not DAMAGE.has(target):
		return false
	var enemy := "blue" if team == "red" else "red"
	var ts: Dictionary = team_state[team]
	var other: Dictionary = team_state[enemy]
	var moving := target in ["moving", "terminal"]
	var blind := 10.0
	if not moving:
		blind = [10.0, 5.0, 3.0, 2.0][mini(3, ts.dart_basic_hits)]
	var loss := 0.0
	if target == "outpost":
		if other.outpost_hp <= 0 or other.outpost_owner != enemy:
			return false
		loss = minf(other.outpost_hp, DAMAGE[target])
		other.outpost_buff_disabled_s = 30.0
		destroy_post(enemy)
	else:
		loss = minf(other.base_hp, DAMAGE[target])
		other.base_hp -= loss
		other.base_min_hp = minf(other.base_min_hp, other.base_hp)
		other.base_buff_disabled_s = 30.0
		ts.dart_base_hits += 1
		if moving or ts.dart_base_hits == 4:
			other.base_armor_open = true
		_share_infantry_xp(team, REWARD[target])
		if target == "random_fixed":
			other.jam_until = maxf(other.jam_until, elapsed_s) + blind
		if moving:
			var rs: Dictionary = rune_state[enemy]
			rs.buff_until = elapsed_s
			rs.buff_remaining_s = 0.0
			rs.buff_type = ""
			rs.attack = 1.0
			rs.cooling = 1.0
			rs.defense = 0.0
			rs.extra_xp = 0.0
			for r in robots.values():
				if r.team != enemy or not r.is_alive:
					continue
				r.clear_crossings()
				var hp_loss := minf(r.hp, roundf(r.max_hp * (0.5 if target == "terminal" else 0.2)))
				r.hp -= hp_loss
				r.other_damage_received += hp_loss
				r.time_since_combat = 0.0
				ts.total_damage += hp_loss
				ts.robot_damage += hp_loss
				if r.hp <= 0.0:
					r._power_off()
	if not moving:
		ts.dart_basic_hits += 1
	other.dart_blind_s += blind
	ts.total_damage += loss
	ts.recent_dart_hit_s = 12.0
	econ_notice.emit("", "%s 方飞镖命中%s，扣除 %d HP" % [team, "前哨" if target == "outpost" else "基地", loss], true)
	if other.base_hp <= 0.0:
		_finish_match_by_ko(team, "飞镖击毁基地")
	return true

func buffs_suspended(team: String) -> bool:
	return team_state[team].get("jam_until", 0.0) > elapsed_s

# === Authoritative Referee System Controls (Single-Player & LAN Host) ===
func referee_set_modes(dart_mode: String, radar_mode: String) -> void:
	if not is_authority():
		return
	if dart_mode in ["auto", "referee", "off"]:
		dart_control_mode = dart_mode
	if radar_mode in ["auto", "referee", "off"]:
		radar_control_mode = radar_mode
	var d_lbl := str({"auto": "自动模拟", "referee": "裁判手动", "off": "已关闭"}.get(dart_control_mode, dart_control_mode))
	var r_lbl := str({"auto": "自动触发", "referee": "裁判手动", "off": "已关闭"}.get(radar_control_mode, radar_control_mode))
	econ_notice.emit("", "裁判设定：飞镖 [%s] · 雷达易伤 [%s]" % [d_lbl, r_lbl], true)

func referee_fire_dart(team: String, hit: bool, target: String = "auto") -> bool:
	if not is_authority() or match_finished or not team in ["red", "blue"]:
		return false
	var ts: Dictionary = team_state[team]
	var enemy := "blue" if team == "red" else "red"
	var other: Dictionary = team_state[enemy]
	var t_lbl := "红" if team == "red" else "蓝"
	var rem := int(ts.get("dart_ammo_rem", 0))
	if rem <= 0:
		econ_notice.emit("", "%s 方飞镖已耗尽 (0/4)，可点击重装" % t_lbl, false)
		return false
	ts["dart_ammo_rem"] = rem - 1
	var resolved := target
	if resolved == "auto" or (resolved == "outpost" and (float(other.get("outpost_hp", 0.0)) <= 0.0 or str(other.get("outpost_owner", "")) != enemy)):
		resolved = "outpost" if (float(other.get("outpost_hp", 0.0)) > 0.0 and str(other.get("outpost_owner", "")) == enemy) else "fixed"
	if not hit:
		econ_notice.emit("", "裁判判定：%s 方飞镖未命中脱靶 (余 %d/4)" % [t_lbl, int(ts["dart_ammo_rem"])], false)
		return true
	var ok := dart_hit(team, resolved)
	if not ok and resolved != "fixed":
		ok = dart_hit(team, "fixed")
	return ok

func referee_refill_darts(team: String, count: int = 4) -> void:
	if not is_authority() or not team in ["red", "blue"]:
		return
	team_state[team]["dart_ammo_rem"] = clampi(count, 0, 8)
	var t_lbl := "红" if team == "red" else "蓝"
	econ_notice.emit("", "裁判重装：%s 方飞镖弹量恢复为 %d 发" % [t_lbl, int(team_state[team]["dart_ammo_rem"])], true)

func referee_trigger_radar_vuln(team: String, duration_s_val: float = 30.0) -> bool:
	if not is_authority() or match_finished or not team in ["red", "blue"]:
		return false
	var ts: Dictionary = team_state[team]
	ts["radar_dbl_active_s"] = maxf(1.0, duration_s_val)
	ts["radar_dbl_total_earned"] = mini(9, int(ts.get("radar_dbl_total_earned", 0)) + 1)
	var t_lbl := "红" if team == "red" else "蓝"
	var e_lbl := "蓝" if team == "red" else "红"
	econ_notice.emit("", "裁判开启：%s 方雷达双倍易伤生效 %.0f 秒 (%s方全队易伤)" % [t_lbl, duration_s_val, e_lbl], true)
	return true

func referee_stop_radar_vuln(team: String) -> void:
	if not is_authority() or not team in ["red", "blue"]:
		return
	team_state[team]["radar_dbl_active_s"] = 0.0
	var t_lbl := "红" if team == "red" else "蓝"
	econ_notice.emit("", "裁判结束：%s 方雷达双倍易伤已关闭" % t_lbl, true)

func referee_open_rune(team: String, large: bool = false) -> bool:
	if not is_authority() or match_finished or not team in ["red", "blue"]:
		return false
	var s: Dictionary = rune.teams[team]
	s.window_type = "large" if large else "small"
	s.chances = maxi(1, int(s.chances))
	s.buff_type = ""
	s.buff_until = 0.0
	s.buff_remaining_s = 0.0
	s.operator_until = 0.0
	var ok := rune.start(team, "referee")
	if ok:
		var t_lbl := "红" if team == "red" else "蓝"
		econ_notice.emit("", "裁判开启：%s 方%s能量机关已点亮 (20 秒)" % [t_lbl, "大" if large else "小"], true)
	return ok

func referee_toggle_base_armor(team: String) -> void:
	if not is_authority() or not team in ["red", "blue"]:
		return
	var cur := bool(team_state[team].get("base_armor_open", false))
	team_state[team]["base_armor_open"] = not cur
	var t_lbl := "红" if team == "red" else "蓝"
	econ_notice.emit("", "裁判设定：%s 方基地护甲已%s" % [t_lbl, "展开" if not cur else "闭合"], true)

func execute_referee_command(cmd: String, payload: Dictionary = {}) -> void:
	if not is_authority():
		return
	match cmd:
		"set_modes":
			referee_set_modes(str(payload.get("dart_mode", dart_control_mode)), str(payload.get("radar_mode", radar_control_mode)))
		"dart_fire":
			referee_fire_dart(str(payload.get("team", "red")), bool(payload.get("hit", true)), str(payload.get("target", "auto")))
		"dart_refill":
			referee_refill_darts(str(payload.get("team", "red")), int(payload.get("count", 4)))
		"radar_start":
			referee_trigger_radar_vuln(str(payload.get("team", "red")), float(payload.get("duration", 30.0)))
		"radar_stop":
			referee_stop_radar_vuln(str(payload.get("team", "red")))
		"rune_open":
			referee_open_rune(str(payload.get("team", "red")), bool(payload.get("large", false)))
		"base_armor":
			referee_toggle_base_armor(str(payload.get("team", "red")))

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
			armor.auto_select(t_key, elapsed_s)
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
					if ts.radar_vuln_enabled:
						r.update_mark(Vector2(nx - rm.x, ny - rm.y).length())
						r.radar_silence = 0.0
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
func on_other_card(robot: Node) -> bool:
	return not contacts.sample(robot).raw.is_empty()

func _key(team: String, kind: String) -> String:
	return ("R_" if team == "red" else "B_") + kind

func controls_post(team: String, site: String) -> bool:
	var t: Dictionary = territories[site + "_outpost"]
	return t.owner == team and not t.get("temporary", false) and team_state[site].outpost_hp > 0.0 and team_state[site].outpost_owner == team

func _at_friendly_post(r: Node) -> bool:
	for site in ["red", "blue"]:
		if controls_post(r.team, site) and team_state[site].outpost_buff_disabled_s <= 0 and contacts.active(r, _key(site, "OUTPOST")):
			return true
	return false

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
	return is_instance_valid(robot) and not robot.weakened and contacts.active(robot, _key(side_team, "FORTRESS"))

func is_at_own_active_fortress(robot: Node) -> bool:
	return is_instance_valid(robot) and is_fortress_active(robot.team) and contacts.claim(robot, _key(robot.team, "FORTRESS"), robots, false)

func _home_base_contact(r: Node) -> bool:
	return team_state[r.team].base_buff_disabled_s <= 0 and contacts.active(r, _key(r.team, "BASE"))

func is_at_own_base_buff(robot: Node) -> bool:
	return is_instance_valid(robot) and not robot.weakened and _home_base_contact(robot)

func is_at_own_vantage(robot: Node) -> bool:
	return is_instance_valid(robot) and not robot.weakened and contacts.active(robot, _key(robot.team, "VANTAGE"))

func is_on_central_highland_deck(robot: Node) -> bool:
	return is_instance_valid(robot) and GameConfig.godot_to_rm(robot.global_position).z >= GameConfig.Field.DECK_HEIGHT - 0.005

func is_at_central_highland_buff(robot: Node) -> bool:
	for key in ["R_CENTRAL_BUFF", "B_CENTRAL_BUFF"]:
		if contacts.claim(robot, key, robots, true):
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
	for ts in team_state.values():
		ts.fortress_breach_progress = 0.0
		ts.fortress_breach_retain = 0.0
	for r in robots.values():
		if not is_instance_valid(r):
			continue
		var site := "blue" if r.team == "red" else "red"
		var ts: Dictionary = team_state[site]
		if ts.base_armor_open:
			_breaches.erase(r.robot_id)
			continue
		var clock: Dictionary = _breaches.get(r.robot_id, {"time": 0.0, "pause": 0.0})
		if is_breaching_enemy_fortress(r):
			clock.time += delta
			clock.pause = 0.0
			if clock.time >= 10.0 - 0.000001:
				ts.base_armor_open = true
				ts.fortress_breach_progress = 0.0
				_breaches.erase(r.robot_id)
				econ_notice.emit("", "%s 占领堡垒满 10 秒，敌方基地护甲展开" % r.robot_id, true)
				continue
		else:
			clock.pause += delta
			if clock.time == 0.0 or clock.pause > 3.000001:
				_breaches.erase(r.robot_id)
				continue
		_breaches[r.robot_id] = clock
		# The shared HUD displays the furthest individual progress only.
		if clock.time > ts.fortress_breach_progress:
			ts.fortress_breach_progress = clock.time
			ts.fortress_breach_retain = clock.pause

func is_base_vulnerable(site: String) -> bool:
	var ts: Dictionary = team_state[site]
	var exposed: bool = ts.base_armor_open or ts.base_armor_temp_open_s > 0.0
	return exposed and ts.base_hp > 0 and not controls_post(site, site)

func rotor_speed(site: String) -> float:
	var enemy := "blue" if site == "red" else "red"
	if elapsed_s >= 180.0 or team_state[site].outpost_ever_destroyed or team_state[enemy].base_armor_open:
		return 0.0
	return rotor_sign * 0.8 * PI * minf(1.0, elapsed_s / 5.0)

func is_at_legal_ammo_exchange_zone(r: Node) -> bool:
	if not is_instance_valid(r) or not r.is_alive or r.weakened:
		return false
	return contacts.active(r, _key(r.team, "SUPPLY")) or _home_base_contact(r) or is_at_own_vantage(r) or _at_friendly_post(r)

func get_buyback_cost(robot: Node = null) -> int:
	## Official RMUC 2027 Table 5-7: ceil(elapsed / 60) * 80 + level * 20 (Sentry = Lv.1, Infantry = actual level)
	var mins := maxi(1, int(ceil(maxf(1.0, elapsed_s) / 60.0)))
	var lv := 1
	if is_instance_valid(robot) and robot.archetype != "tunnel_sentry":
		lv = clampi(int(robot.level), 1, 10)
	return mins * 80 + lv * 20

func get_remote_heal_cost() -> int:
	return 50 + ceili(20.0 * elapsed_s / 60.0 - 0.000001)

const REMOTE_ROUNDS := 100
const REMOTE_PRICE := 150

func round_cost(r: Node) -> int:
	return int(GameConfig.rules_data.economy.ammo_42mm_gold_cost) if r.archetype == "hero" else 1

func ammo_room(r: Node) -> int:
	if r.archetype == "hero":
		return maxi(0, int(GameConfig.rules_data.economy.ammo_42mm_team_limit) - int(team_state[r.team].ammo_42mm_bought))
	# Table 5-7 caps paid allowance per team. Reservations are charged at order time.
	return maxi(0, 1000 - int(team_state[r.team].ammo_17mm_bought))

func supply_limit(r: Node) -> int:
	if not is_at_legal_ammo_exchange_zone(r):
		return 0
	var available := mini(ammo_room(r), floori(float(team_state[r.team].gold) / round_cost(r)))
	return available - available % 10

func remote_available(r: Node, action: String) -> bool:
	if not r.is_alive or r.weakened or r.time_since_combat < 6.0:
		return false
	var gold := int(team_state[r.team].gold)
	match action:
		"remote_heal":
			return r.hp < r.max_hp and r.remote_heal_cd <= 0 and gold >= get_remote_heal_cost()
		"remote_ammo":
			return r.archetype != "hero" and r.ammo_delivery_s <= 0 and ammo_room(r) >= REMOTE_ROUNDS and gold >= REMOTE_PRICE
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
			if can_open_rune(r) and rune.start(r.team, r.robot_id):
				econ_notice.emit(r.robot_id, "能量机关已开启，请在 20 秒内击打亮起的装甲", true)

func try_buy_ammo(robot: Node, want_amount: int = 100) -> bool:
	if not is_authority() or not is_instance_valid(robot):
		return false
	var t: String = robot.team
	if not team_state.has(t):
		return false
	if not is_at_legal_ammo_exchange_zone(robot):
		emit_signal("econ_notice", robot.robot_id, "请前往己方补给区/基地/友方前哨站/制高点买弹", false)
		return false
	var remaining := ammo_room(robot)
	if remaining < 10:
		emit_signal("econ_notice", robot.robot_id, "全队本局该口径弹丸已达兑换上限", false)
		return false
	var buy_n := mini(supply_limit(robot), want_amount)
	buy_n -= buy_n % 10
	if buy_n < 10:
		emit_signal("econ_notice", robot.robot_id, "金币不足，无法买弹", false)
		return false
	var caliber := 42 if robot.archetype == "hero" else 17
	var cost := buy_n * round_cost(robot)
	team_state[t].gold -= cost
	team_state[t]["ammo_%dmm_bought" % caliber] += buy_n
	robot.ammo += buy_n
	econ_notice.emit(robot.robot_id, "购买 +%d 发 %dmm 弹丸 (-%d 金币, 队余上限 %d)" % [buy_n, caliber, cost, remaining - buy_n], true)
	return true

func try_buyback(robot: Node) -> bool:
	if not is_authority() or not is_instance_valid(robot):
		return false
	if robot.penalty.ejected:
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
	if robot.hp >= robot.max_hp or robot.remote_heal_cd > 0.0:
		return false
	var t: String = robot.team
	var cost := get_remote_heal_cost()
	var avail_gold := float(team_state[t]["gold"])
	if avail_gold < float(cost):
		emit_signal("econ_notice", robot.robot_id, "金币不足，远程补血需 %d 金币 (当前 %d)" % [cost, int(avail_gold)], false)
		return false
	team_state[t]["gold"] = maxf(0.0, avail_gold - float(cost))
	robot.remote_heal_cd = 6.0
	robot.remote_heal_uses += 1
	econ_notice.emit(robot.robot_id, "已支付 %d 金币，6 秒后回血" % cost, true)
	return true

func _step_supply_and_outpost_heal(delta: float) -> void:
	for r in robots.values():
		if not is_instance_valid(r) or not r.is_alive:
			continue
		var t: String = r.team
		var lam := get_logistics_lambda(t)
		var at_sup := contacts.active(r, _key(t, "SUPPLY"))
		var at_base := _home_base_contact(r)
		var at_friendly_outpost := _at_friendly_post(r)
		if r.weakened and r.buyback_gun_lock_timer <= 0.0 and (at_sup or at_base or at_friendly_outpost):
			r.weakened = false
			r.invuln_timer = minf(r.invuln_timer, maxf(0.0, 10.0 - r.weakened_invuln_elapsed))
			var cure_loc := "补给区" if at_sup else ("基地" if at_base else "友方前哨站")
			emit_signal("econ_notice", r.robot_id, "已在%s解除虚弱状态！" % cure_loc, true)

		if r.weakened:
			continue
		if is_at_own_vantage(r):
			r.reward_first_card("vantage")
		if is_fortress_active(t):
			is_at_own_active_fortress(r)
		else:
			contacts.release(_key(t, "FORTRESS"))

		# Official RMUC 2027 Sec 5.4.2: Sentry accrues +100 free allowable ammo per minute claimable at OWN_SUPPLY (Infantry MUST buy with gold!)
		if r.archetype == "tunnel_sentry":
			var expected_grants := floori(minf(elapsed_s + 0.000001, duration_s - 0.000001) / 60.0)
			if expected_grants > int(r.sentry_free_ammo_grants):
				r.sentry_free_ammo_bank += float(expected_grants - int(r.sentry_free_ammo_grants)) * 100.0
				r.sentry_free_ammo_grants = expected_grants

		var sup_rate := 0.25 if (elapsed_s >= 240.0 and float(r.time_since_combat) >= 6.0) else 0.10
		if at_sup:
			r.heal_per_second(r.max_hp * sup_rate * lam, delta)
			if r.archetype == "tunnel_sentry" and r.sentry_free_ammo_bank >= 1:
				var claim := floori(r.sentry_free_ammo_bank)
				if claim > 0:
					r.ammo = int(r.ammo) + claim
					r.sentry_free_ammo_bank -= float(claim)
					emit_signal("econ_notice", r.robot_id, "哨兵在补给区领取 +%d 发免费允许发弹量" % claim, true)
		elif at_friendly_outpost:
			r.heal_per_second(r.max_hp * sup_rate * 0.5 * lam, delta)

# Table 5-21. A building's owner and the controller of its site can differ.
func _set_control(id: String, owner: String, temporary: bool) -> void:
	var t: Dictionary = territories[id]
	t.owner = owner
	t.temporary = temporary
	t.progress = 0.0
	t.contester = ""
	t.rebuild_progress = 0.0
	if id.ends_with("_outpost") and not temporary:
		var site := id.get_slice("_", 0)
		var ts: Dictionary = team_state[site]
		if ts.outpost_hp <= 0.0 and ts.outpost_owner != owner:
			ts.outpost_owner = owner
			ts.outpost_hp = 500.0
			econ_notice.emit("", "%s 前哨站易主，重建为 %s 方 500 HP" % [site, owner], true)

func destroy_post(site: String) -> void:
	var state: Dictionary = team_state[site]
	state.outpost_hp = 0.0
	state.outpost_ever_destroyed = true
	var id := site + "_outpost"
	var t: Dictionary = territories[id]
	# If the attacker already has temporary control, rebuild at once.
	# Otherwise the original defenders can only hold the ruins temporarily.
	_set_control(id, t.owner, t.owner == state.outpost_owner)

func _step_territories(delta: float) -> void:
	_territory_time += delta
	contacts.time_s = maxf(elapsed_s, _territory_time)
	for tid in territories.keys():
		var ter: Dictionary = territories[tid]
		var red_in := false
		var blue_in := false
		for nid in ter.nodes:
			for r in robots.values():
				if not is_instance_valid(r) or not r.is_alive or r.weakened:
					continue
				if nid.ends_with("_CENTRAL_BUFF"):
					if not contacts.claim(r, nid, robots, true):
						continue
				elif nid.ends_with("_FORTRESS"):
					var site: String = tid.get_slice("_", 0)
					if r.team == site:
						if not is_at_own_active_fortress(r):
							continue
					elif elapsed_s < 180.0 or territories[site + "_outpost"].owner != r.team or not is_on_fortress_platform(r, site):
						continue
				elif not contacts.active(r, nid):
					continue
				if r.team == "red": red_in = true
				else: blue_in = true
		var owner: String = ter["owner"]
		ter.contested = red_in and blue_in
		if ter.contested:
			if ter.temporary:
				ter.progress = 0.0  # The temporary holder is present again.
			continue
		var owner_in := red_in if owner == "red" else blue_in
		var opponent := "blue" if owner == "red" else "red"
		if ter.temporary:
			# Losing temporary control needs five consecutive inactive seconds,
			# even if the entire site is empty. A returning holder resets the clock.
			ter.progress = 0.0 if owner_in else ter.progress + delta
			if ter.progress >= 5.0 - 0.000001:
				_set_control(tid, opponent, false)
		else:
			var attacking := blue_in if owner == "red" else red_in
			ter.progress = maxf(0.0, ter.progress + (delta if attacking else -delta))
			if ter.progress >= 5.0 - 0.000001:
				_set_control(tid, opponent, true)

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
	winner_team = "draw"
	end_reason = "时间到 · 平局"
	# §5.8. Standing structures are not tie breakers.
	for row in [
		["控制度", team_state.red.control, team_state.blue.control],
		["全队攻击伤害", team_state.red.total_damage, team_state.blue.total_damage],
		["全队剩余血量", _get_team_alive_robot_hp("red"), _get_team_alive_robot_hp("blue")]
	]:
		if absf(row[1] - row[2]) > 0.000001:
			winner_team = "red" if row[1] > row[2] else "blue"
			end_reason = "时间到 · %s领先 (%.2f vs %.2f)" % row
			break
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
				var victim_lv := 1 if tgt_r.archetype == "tunnel_sentry" else int(tgt_r.level)
				var shooter_lv := int(attacker.level) if is_instance_valid(attacker) else 1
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
						var lv_diff := maxi(0, victim_lv - shooter_lv)
						attacker.grant_xp(50.0 * victim_lv * (1.0 + 0.2 * lv_diff))
		"outpost":
			var site_t := "red" if target_owner.begins_with("red") else ("blue" if target_owner.begins_with("blue") else target_team)
			var ohp0: float = float(team_state[site_t]["outpost_hp"])
			if ohp0 <= 0.0:
				return
			var owning: String = team_state[site_t].outpost_owner
			if owning == atk_team:
				return
			var defense := maxf(get_tech_core_def_bonus(owning), get_rune_def_bonus(owning))
			var out_dmg := roundf(eff_raw_damage * (1.0 - defense))
			var ohp1: float = maxf(0.0, ohp0 - out_dmg)
			team_state[site_t]["outpost_hp"] = ohp1
			dealt_dmg = maxf(0.0, ohp0 - ohp1)
			if ohp1 <= 0.0:
				destroy_post(site_t)
			if is_instance_valid(attacker) and attacker.archetype != "tunnel_sentry" and attacker.has_method("grant_xp") and dealt_dmg > 0.0:
				attacker.grant_xp(dealt_dmg * 2.0)
		"base":
			# Official RMUC 2027 Real-Field Rule: Ground robots can ONLY hit lower Base armor once vulnerable!
			if not is_base_vulnerable(target_team):
				return
			var dmg_mult := 1.0 - maxf(get_tech_core_def_bonus(target_team), get_rune_def_bonus(target_team))
			var bhp0: float = float(team_state[target_team]["base_hp"])
			if bhp0 <= 0.0:
				return
			var next_hp := maxf(0.0, bhp0 - roundf(eff_raw_damage * dmg_mult))
			team_state[target_team]["base_hp"] = next_hp
			team_state[target_team]["base_min_hp"] = minf(float(team_state[target_team].get("base_min_hp", BASE_MAX_HP)), next_hp)
			dealt_dmg = maxf(0.0, bhp0 - next_hp)
			if is_instance_valid(attacker) and attacker.archetype != "tunnel_sentry" and attacker.has_method("grant_xp") and dealt_dmg > 0.0:
				attacker.grant_xp(ceilf(dealt_dmg * 0.5))
			get_fortress_reserve_remaining(target_team)
			if next_hp <= 0.0:
				var win_t := "blue" if target_team == "red" else "red"
				var lose_lbl := "红方" if target_team == "red" else "蓝方"
				_finish_match_by_ko(win_t, "击毁%s基地" % lose_lbl)
	if dealt_dmg > 0.0:
		if atk_team in ["red", "blue"]:
			team_state[atk_team]["total_damage"] = float(team_state[atk_team].get("total_damage", 0.0)) + dealt_dmg
		emit_signal("hit_event", target_owner, attacker_id, dealt_dmg, target_type)

# Reserve space for per-robot referee timers in LAN frames. The RL bridge
# still receives all simulation inputs, including radar and information waves.
const LAN_TEAM_FIELDS := [
	"base_hp", "base_min_hp", "base_armor_open", "base_armor_temp_open_s",
	"base_buff_disabled_s", "outpost_buff_disabled_s", "outpost_hp", "outpost_owner",
	"fortress_breach_progress", "fortress_reserve_used", "gold", "control",
	"total_damage", "kills", "tech_core_level", "radar_dbl_active_s", "info_wave_fresh",
	"outpost_ever_destroyed", "ammo_17mm_bought", "ammo_42mm_bought", "jam_until", "dart_blind_s",
	"dart_ammo_rem", "dart_base_hits", "radar_dbl_charges", "radar_dbl_total_earned",
]

func serialize_match_state(lan := false) -> Dictionary:
	var teams := {}
	if lan:
		for team in team_state:
			var state := {}
			for key in LAN_TEAM_FIELDS:
				state[key] = team_state[team][key]
			teams[team] = state
	else:
		teams = team_state.duplicate(true)
	var data := {
		"elapsed_s": elapsed_s,
		"rotor": rotor_sign,
		"temp": territories.keys().filter(func(k): return territories[k].temporary),
		"running": match_running,
		"finished": match_finished,
		"winner_team": winner_team,
		"end_reason": end_reason,
		"dart_mode": dart_control_mode,
		"radar_mode": radar_control_mode,
		"teams": teams,
		"runes": rune.snapshot_teams(lan),
		"rune_shaft": rune.shaft.duplicate(),
		"territories": {
			"red_outpost": territories["red_outpost"]["owner"],
			"blue_outpost": territories["blue_outpost"]["owner"],
			"red_base": territories["red_base"]["owner"],
			"blue_base": territories["blue_base"]["owner"],
		},
	}
	if not lan:
		var details := {}
		for key in territories:
			var t: Dictionary = territories[key]
			details[key] = {"owner": t.owner, "temporary": t.temporary, "progress": t.progress, "contested": t.contested}
		data["territory_details"] = details
	return data

func apply_network_match_state(d: Dictionary) -> void:
	elapsed_s = float(d.get("elapsed_s", elapsed_s))
	contacts.time_s = elapsed_s
	rotor_sign = float(d.get("rotor", 1.0))
	match_running = bool(d.get("running", match_running))
	match_finished = bool(d.get("finished", match_finished))
	winner_team = str(d.get("winner_team", winner_team))
	end_reason = str(d.get("end_reason", end_reason))
	dart_control_mode = str(d.get("dart_mode", dart_control_mode))
	radar_control_mode = str(d.get("radar_mode", radar_control_mode))
	if d.has("teams"):
		team_state = d["teams"]
	if d.has("runes"):
		rune.restore_teams(d["runes"])
	if d.has("rune_shaft"):
		rune.shaft = d["rune_shaft"]
		_place_rotor()
	if d.has("territories"):
		for k in d["territories"].keys():
			if territories.has(k):
				territories[k]["owner"] = d["territories"][k]
				territories[k]["temporary"] = k in d.get("temp", [])
