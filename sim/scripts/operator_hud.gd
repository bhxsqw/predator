extends "res://scripts/operator_panels.gd"
## First-person RMUC dashboard. Keep the empty client slots in the 3v3 simulator.
const Portraits = preload("res://scripts/robot_portraits.gd")
const SLOTS := [1, 2, 3, 4, 6, 7]
const MAP := Rect2(1460, 772.5, 400, 215)
const LOWER_OFFSET := Vector2(0, 0.5)
const DRIVE_KEYS := [KEY_W, KEY_A, KEY_S, KEY_D, KEY_LEFT, KEY_RIGHT, KEY_UP, KEY_DOWN]
var _input_keys := [KEY_SHIFT, KEY_CTRL] + DRIVE_KEYS + [KEY_SPACE, KEY_R, KEY_X, KEY_Q, KEY_E, KEY_1, KEY_2, KEY_3, KEY_4, KEY_5, KEY_6,
	KEY_V, KEY_TAB, KEY_H, KEY_O, KEY_I, KEY_QUOTELEFT, KEY_F, KEY_Y, KEY_N, KEY_F1, KEY_F8, KEY_M, KEY_P, KEY_F12]

var system_messages: Array = []
var robot_messages: Array = []
var _elapsed := 0.0
var _trigger := ""
var _trigger_mouse := 0
var _control := ""
var _control_mouse := 0
var _last_kill := -INF
var _streak := 0
var _victim: Node

func reset_vehicle() -> void:
	robot_messages.clear()
	_last_kill = -INF
	_streak = 0
	_victim = null
	_trigger = ""
	_trigger_mouse = 0
	_control = ""
	_control_mouse = 0
	queue_redraw()

func refresh(delta: float) -> void:
	_elapsed += delta
	if _elapsed >= 1.0 / 30.0:
		_elapsed = 0.0
		refresh_inputs()

func _draw() -> void:
	var player: Node = hud.controlled_robot
	# Mask the observer camera while a LAN client is waiting for its own car.
	if not is_instance_valid(player):
		draw_rect(Rect2(Vector2.ZERO, size), Color("7e7e7e"))
	elif player.first_person and player.is_alive and player.overheat_active:
		draw_rect(Rect2(Vector2.ZERO, size), Color.BLACK)
	begin_canvas()
	if is_instance_valid(player) and MatchRules.team_state[player.team].get("dart_blind_s", 0.0) > 0.0:
		draw_rect(Rect2(0, 0, 1920, 1080), Color.BLACK)
		label(960, 540, "飞镖命中  ·  %.1f 秒后恢复" % MatchRules.team_state[player.team].dart_blind_s, 25)
		return
	var robots := MatchRules.get_all_robots() if is_instance_valid(player) else []
	_draw_clock(is_instance_valid(player))
	_draw_team("red", -1, player, robots)
	_draw_team("blue", 1, player, robots)
	_draw_links()
	_draw_messages()
	# Bottom-anchored widgets in the client round to the next scanline at 1440p.
	canvas_origin(LOWER_OFFSET)
	_draw_vehicle(player)
	_draw_inputs()
	_draw_map(player, robots)
	canvas_origin()
	if MatchRules.match_finished and is_instance_valid(player):
		return
	if is_instance_valid(player) and not player.is_alive:
		_draw_revive(player)
	else:
		_draw_sights(player)
	if is_instance_valid(_victim) and MatchRules.elapsed_s - _last_kill < 2.0 and is_instance_valid(player):
		_draw_kill(player)
	if not is_instance_valid(player):
		return
	_draw_rune(player)
	_draw_exchange(player)
	if controls.help:
		_draw_help()
	elif controls.scores:
		_draw_scores(player, {"red": lineup_for("red", robots, player), "blue": lineup_for("blue", robots, player)})
	elif controls.damage:
		_draw_damage(player)
	elif controls.panel == "map":
		draw_rect(Actions.MAP, Color("111721"))
		_draw_map(player, robots, Actions.MAP)
		draw_rect(Rect2(480, 841, 960, 48), Color("090f14e6"))
		label(960, 864, "A  攻击       B  防御       I  警戒       其他字母  自定义          [%s]  单击标记       M  关闭" % OS.get_keycode_string(controls.marker_key), 17, ICE, regular, 944)
	elif controls.uses_cursor():
		_draw_supply(player)

func _draw_clock(connected: bool) -> void:
	art("notepad_round_middle_bg", 960, 60, 480, 120)
	art("notepad_round_left_bg", 850, 60, 88, 56)
	art("notepad_round_right_bg", 1070, 60, 88, 56)
	label(960, 11.7, "Round 1/1" if connected else "Round -/-", 14, ICE, bold)
	var seconds := ceili(maxf(0, MatchRules.duration_s - MatchRules.elapsed_s))
	if connected:
		label(960, 52, "%d:%02d" % [seconds / 60, seconds % 60], 39, ALERT if seconds <= 10 else ICE, digits)
	else:
		for x in [932, 946, 972, 986]:
			draw_rect(Rect2(x - 5, 52, 10, 4), ICE)
		for y in [48, 60]:
			draw_rect(Rect2(957, y, 6, 4), ICE)
	art("BattleVolumn_Bg@2x", 960, 141, 226, 98)
	art("ic_gold@2x", 960, 141.6, 30, 30)

func _draw_team(team: String, side: int, player: Node, robots: Array) -> void:
	var state: Dictionary = MatchRules.team_state[team]
	var connected := is_instance_valid(player)
	var own: bool = team == (player.team if connected else hud.waiting_team)
	var red := side < 0
	var x := 960.0 + 448 * side
	var hp := ceili(state.base_hp) if connected else 0
	art(team + "_base_blood_light", x - 10 * side, 68, 467.5, 67.5)
	art(team + "_base_blood_bottom", x, 67, 440, 50)
	meter(team + "_base_blood_top_full", x - 10 * side, 68, 420, 40, hp / MatchRules.BASE_MAX_HP, red)
	art(team + "_base_cover", x - 220.6 * side, 69.5, 64, 60)
	art(team + "_base_blood_border", x, 67, 440, 50)
	art(team, 960 + 206 * side, 54, 72, 72)
	label(x + 158 * side, 67, str(hp), 27, WHITE, digits, 84,
		HORIZONTAL_ALIGNMENT_RIGHT if red else HORIZONTAL_ALIGNMENT_LEFT)
	var points := int(state.control) if connected else 0
	if points == 0:
		art("notepad_score_left_0" if red else "notepad_score_right_0", 960 + 108 * side, 60, 54, 54)
	else:
		label(960 + 107 * side, 60, str(points), 32 if points < 100 else 23, WHITE, digits)
	if connected:
		var defense := MatchRules.get_tech_core_def_bonus(team)
		if defense > 0.0:
			var badge_x := x - 160 * side
			art(team + "_defence_bg", badge_x, 98, 122, 20)
			art("defense_" + team + "@2x", badge_x - 15, 98, 16, 16)
			label(badge_x + 9, 98, "%d%%" % roundi(100 * defense), 15, WHITE, digits)
	_draw_outpost(team, side, ceili(state.outpost_hp) if connected else -1)
	var gold_x := 960 + 59 * side
	if own:
		label(gold_x, 142, str(int(state.gold)) if connected else "0", 20, WHITE, digits)
	else:
		art(team + "_hide_coin", gold_x, 142.5, 75, 50)
	var lineup := lineup_for(team, robots, player)
	for i in SLOTS.size():
		_draw_slot(team, side, 960.0 + side * (260 + 120 * i), SLOTS[i], lineup.get(SLOTS[i]), own)
	if lineup.size() > SLOTS.size():
		label(960 + side * 215, 142, "+%d" % (lineup.size() - SLOTS.size()), 16)

func _draw_outpost(team: String, side: int, hp: int) -> void:
	var x := 960 + 829.5 * side
	var bar_x := 960 + 716 * side
	art(team + "_wingman_bg", 960 + 732 * side, 51, 128, 28)
	art(team + "_outpost", 960 + 755 * side, 51, 80, 24)
	art("circle_gray@2x", x, 62.6, 50, 50)
	art("circle_gray@2x", x, 62.6, 40, 40)
	art(team + "_outpost_avatar", x, 62.6, 30, 30)
	art(team + "_outpost_avatar" if hp > 0 else "offline", 960 + 701 * side, 51, 24, 24)
	if hp < 0:
		art(team + "_wingman_blood_abnormal", bar_x, 74, 126, 32)
	else:
		art(team + "_wingman_blood_bg", bar_x, 74, 126, 32)
		meter(team + "_wingman_blood_normal", bar_x, 74, 126, 32, hp / MatchRules.OUTPOST_MAX_HP, side < 0)
		label(bar_x, 74, str(hp), 19, WHITE, digits)
	# The simulator rebuilds via territory capture and has no stock of rebuilds.
	var note := "剩余重建次数:0"
	if hp == 0:
		var territory: Dictionary = MatchRules.territories[team + "_outpost"]
		note = "重建中 %d%%" % roundi(territory.rebuild_progress * 20) if territory.rebuild_progress > 0 else "等待重建"
	elif hp > 0:
		note = "前哨站在线" if not MatchRules.team_state[team].outpost_ever_destroyed else "已重建"
	label(x, 100.5, note, 12, WHITE, bold)

# LAN can contain several cars of one class. Keep the controlled car in its
# numbered position and place extras in free positions before counting overflow.
func lineup_for(team: String, robots: Array, player: Node) -> Dictionary:
	var slots := {}
	var extras := []
	for r in robots:
		if not is_instance_valid(r) or r.team != team:
			continue
		var number: int = Portraits.NUMBERS[r.archetype]
		if not slots.has(number):
			slots[number] = r
		elif r == player:
			extras.append(slots[number])
			slots[number] = r
		else:
			extras.append(r)
	for r in extras:
		var next := 8 + maxi(slots.size() - SLOTS.size(), 0)
		for number in SLOTS:
			if not slots.has(number):
				next = number
				break
		slots[next] = r
	return slots

func _draw_slot(team: String, side: int, x: float, number: int, r: Node, own: bool) -> void:
	var dead: bool = is_instance_valid(r) and not r.is_alive
	var suffix := "_dead" if dead else ""
	var prefix := team + "_teammate_"
	var bar_x := x - side * 11.0
	var tint := RED if side < 0 else BLUE
	art(prefix + "bg" + suffix, x, 144, 112, 72)
	art(prefix + "id_" + str(number), x + side * 42, 149, 30, 48, Color("ffffff80") if dead else Color.WHITE)
	if not is_instance_valid(r):
		art("teammate_nologin", bar_x, 169, 82 * side, 14, tint)
		return
	var sentry: bool = r.archetype == "tunnel_sentry"
	# TeammateAtlas pairs the ground portrait with separate Chinese role art.
	art(prefix + "avatar_soldier" + suffix, x + side * 2.2, 135.7, 100, 56)
	var role := "sentry" if sentry else "soldier"
	if r.archetype == "hero":
		label(x + side * 12, 143, "英雄", 15, WHITE, bold)
	else:
		art(prefix + "avatar_" + role + "_name" + suffix, x + side * 12.3, 142.8, 72, 40.5)
	if dead:
		label(x + side * 9, 132, "%ds" % ceili(r.respawn_timer), 18, WHITE, digits)
	elif not sentry and r.archetype != "hero":
		art("teammate_level_" + str(clampi(r.level, 1, 10)), x - 30 * side, 154, 29, 28)
	art(team + "bg", bar_x, 169, 82, 14, Color("707070"))
	var cells := "blood_" + str(clampi(roundi(r.max_hp / 50.0), 3, 8))
	art(cells, bar_x, 169, 82, 14, Color("686868"))
	meter(cells, bar_x, 169, 82, 14, r.hp / r.max_hp, side > 0, tint)
	if r.invuln_timer > 0:
		art("teammate_invincible", bar_x, 169, 82 * side, 14)
	if own and not dead:
		art(team + "_bullet_bg", x - side * 4, 184, 112, 18)
		art(team + "_bullet_icon_17", x - 20, 184, 18, 18)
		label(x + 3, 184, str(r.ammo), 16, WHITE, digits)

func _locked(r: Node) -> bool:
	return r.auto_aim_active and ((r.ext_aim_valid and not r.rune_mode) or r._player_builtin_aim_locked)

func _heat_color(r: Node) -> Color:
	var heat: float = r.heat / r.heat_limit
	return ALERT if heat >= 0.75 else (GOLD if heat >= 0.5 else WHITE)

func _draw_sights(r: Node) -> void:
	art("crosshair_bg_single", 960, 540, 976, 542)
	art("crosshair_slid_circle_bg", 960, 540, 256, 256)
	art("crosshair_border_right", 1396, 540, 94, 146)
	var speed := "0"
	var amount := 0
	var color := WHITE
	var ammo_color := WHITE
	if is_instance_valid(r):
		speed = "%.1f" % r.spec.bullet_speed
		amount = r.ammo
		label(1394, 632, "Q  打符 · 单发" if r.rune_mode else "E  打车 · 连发", 16, GOLD if r.rune_mode else ICE, bold)
		var heat_tint := _heat_color(r)
		var heat_sprite := "red" if heat_tint == ALERT else ("yellow" if heat_tint == GOLD else "white")
		heat_sector("crosshair_slid_circle_" + heat_sprite, r.heat / r.heat_limit)
		if r.overheat_active and not r.weakened:
			art("crosshair_tip_overheart2025_chs", 960, 441, 200, 62)
		var reserve := 0
		if r.archetype != "hero" and MatchRules.is_at_own_active_fortress(r):
			reserve = int(MatchRules.get_fortress_reserve_remaining(r.team))
		if reserve > 0:
			label(1395, 594, "+%d" % reserve, 17, ICE, digits)
		elif amount < 1:
			ammo_color = ALERT
		if r.auto_aim_active:
			color = ICE if _locked(r) else GOLD
		if hud.hit_flash_timer > 0:
			color = ALERT
			label(1002, 514, "-%d" % roundi(hud.last_hit_damage), 18, ALERT, digits)
	art("crosshair_middle", 960, 540, 56, 56, color)
	label(1394, 485, "射击初速度", 12, WHITE, bold)
	label(1394, 512, speed, 20, WHITE, digits)
	label(1394, 539, "允许发弹量", 12, WHITE, bold)
	label(1394, 566, str(amount), 20, ammo_color, digits)

func _draw_vehicle(r: Node) -> void:
	var connected := is_instance_valid(r)
	var team: String = r.team if connected else "red"
	var prefix := team + "_statusbar_"
	art(prefix + "blood_background", 340, 935, 380, 64)
	art("statusbar_energy_background", 282.5, 968, 300, 30)
	art("airplane_statusbar_slid_bg", 274.6, 980.3, 291.2, 30)
	if not connected:
		art("statusbar_cover", 142, 950, 103.7, 90)
		art(prefix + "avatar_empty", 120, 900, 180, 152)
		label(267, 935, "0 / 0", 20, WHITE, digits)
		return
	var sentry: bool = r.archetype == "tunnel_sentry"
	# The left end sits underneath the portrait. Fill the exposed portion only.
	meter(prefix + "blood_slid", 340, 935, 380, 64, 0.08 + 0.92 * r.hp / r.max_hp)
	label(269.3, 935, "%d / %d" % [ceili(r.hp), r.max_hp], 21, WHITE, digits)
	meter("statusbar_energy", 282.5, 968, 300, 30, 1.0 - r.heat / r.heat_limit)
	var speed: float = Vector2(r.velocity.x, r.velocity.z).length()
	meter("statusbar_energy", 275, 980.3, 303, 30, speed / maxf(0.01, r._effective_speed()), false, Color("ff82ab"))
	art("statusbar_cover", 142, 950, 103.7, 90)
	art(prefix + ("avatar_empty" if sentry else "avatar_infantry"), 120, 900, 180, 152)
	if sentry:
		draw_texture_rect(Portraits.portrait(team, r.archetype), Rect2(24, 848, 158, 125), false)
	elif r.archetype != "hero":
		var level := clampi(r.level, 1, 10)
		var xp := 1.0
		if level < 10:
			var steps := GameConfig.INF_XP_THRESHOLDS
			xp = inverse_lerp(steps[level - 1], steps[level], r.xp)
		art(prefix + "expbar_bg", 49.6, 913, 32, 92)
		var src: Rect2 = Regions.REGIONS["statusbar_expbar"]
		xp = clampf(xp, 0.0, 1.0)
		if xp > 0:
			src.position.y += src.size.y * (1.0 - xp)
			src.size.y *= xp
			draw_texture_rect_region(sheet, Rect2(35.6, 957.6 - xp * 88, 23, xp * 88), src)
		art("teammate_level_" + str(level), 62, 864.6, 39, 38)
	art(prefix + "id_border", 99.8, 965, 64, 64)
	label(99.8, 965, str(Portraits.NUMBERS[r.archetype]), 24, WHITE, digits)
	_draw_modules(r)
	var notices := PackedStringArray()
	if sentry:
		var budgets: Dictionary = r.enh_budgets
		var mode: String = r.STANCE_CN.get(r.stance, r.stance)
		if r.is_stance_decayed():
			mode += " · 衰减"
		elif r.stance_cd > 0.05:
			mode += " %.1fs" % r.stance_cd
		label(350, 873, "%s    机 %.0f    攻 %.0f    防 %.0f    备弹 %d" % [
			mode, budgets.enh_mobile, budgets.enh_attack, budgets.enh_defense, r.sentry_free_ammo_bank], 15, ICE, bold, 390)
	if r.cad_rig.leg:
		var pose := "收腿上阶" if r.climbing_step() else ("站高" if r.stand_high else "低姿")
		var heading := "回正中" if r.leg_returning else ("180° 反向　X 回正" if r.leg_reversed else "0° 正向")
		if sentry:
			if r.stand_high or r.climbing_step():
				notices.append(pose)
			if r.leg_reversed or r.leg_returning:
				notices.append(heading)
		else:
			var highlight: bool = r.stand_high or r.climbing_step() or r.leg_reversed or r.leg_returning
			label(327, 873, "R  " + pose + "　" + heading, 16, GOLD if highlight else ICE, bold, 336)
	if r.permanent_gun_lock:
		notices.append("本局发射机构锁定")
	elif r.buyback_gun_lock_timer > 0:
		notices.append("禁火 %.1fs" % r.buyback_gun_lock_timer)
	elif r.invuln_timer > 0:
		notices.append("无敌 %ds" % ceili(r.invuln_timer))
	if r.radar_vulnerability() > 0:
		notices.append("雷达易伤 +%d%%" % roundi(100 * r.radar_vulnerability()))
	if MatchRules.buffs_suspended(team):
		notices.append("地形与能量机关增益暂停")
	if r.crossing_def_timer > 0.0:
		notices.append("跨越防御 +%d%% %ds" % [50 if r.active_crossing_types.size() >= 2 else 25, ceili(r.crossing_def_timer)])
	if r.tunnel_cooling_timer > 0:
		notices.append("隧道冷却 %ds" % ceili(r.tunnel_cooling_timer))
	if not r.first_person:
		notices.append("第三人称")
	if not notices.is_empty():
		label(365, 899, "    ".join(notices), 15, GOLD, bold, 410)
	if r.is_alive and r.time_since_combat < 6.0:
		label(576, 935, "%ds 后脱战" % ceili(6.0 - r.time_since_combat), 14, GOLD, bold)

func _draw_modules(r: Node) -> void:
	var active := "green" if r.is_alive else "red"
	var folded: bool = r.tunnel_fold_state != "normal"
	var blocked: bool = folded or r.weakened or r.buyback_gun_lock_timer > 0.0 or r.overheat_active or r.permanent_gun_lock
	var aim := "自瞄锁定" if _locked(r) else ("自瞄搜索" if r.auto_aim_active else "自瞄")
	var link := "green" if Input.mouse_mode == Input.MOUSE_MODE_CAPTURED else "yellow"
	var items := [
		[55, 1025, "机器人", active], [142, 1025, "遥控器", "red"],
		[230, 1025, "自定义控制器", link], [372, 1025, "图传", "green"], [445, 1025, "RFID识别", active],
		[55, 1060, "模块", active], [142, 1060, "UWB", "green"],
		[230, 1060, aim, "green" if _locked(r) else "yellow"],
		[326, 1060, "小陀螺" if r.spin_top_enabled else "底盘", active],
		[407, 1060, "折叠" if folded else "云台", "yellow" if folded else active],
		[488, 1060, "42mm电源" if r.archetype == "hero" else "17mm电源", "red" if blocked else active]
	]
	for item in items:
		art("statusbar_signallamp_" + item[3] + "_single", item[0], item[1], 32, 32)
		label(item[0] + 77, item[1], item[2], 17, WHITE, regular, 124, HORIZONTAL_ALIGNMENT_LEFT)

func _draw_revive(r: Node) -> void:
	var cost := MatchRules.get_buyback_cost(r)
	var enough: bool = MatchRules.team_state[r.team].gold >= cost
	var progress: float = r.dead_elapsed / maxf(0.01, r.respawn_timer + r.dead_elapsed)
	art("MaskTips-Ad-320", 960, 540, 580, 300)
	label(960, 470, "机器人阵亡    %.1f s" % r.respawn_timer, 27, ICE, bold, 400)
	art("revivebg", 960, 502, 250, 10)
	meter("revive", 960, 502, 248, 20, progress)
	art("buy_revive_able" if enough else "buy_revive_unable", 855, 548, 185, 45)
	art("ic_gold@2x", 792, 548, 26, 24)
	label(871, 548, "%d   [F1] 立即复活" % cost, 15, WHITE if enough else ALERT, bold)
	var ready: bool = r.respawn_timer <= 0.0
	art("buy_revive_able" if ready else "buy_revive_unable", 1065, 548, 185, 45)
	label(1065, 548, "[Y] 免费复活" if ready else "等待免费复活", 17, ICE if ready else DIM, bold)
	art("buy_revive_tipbg", 960, 616, 466, 54)
	label(960, 606, "免费复活后仅有 10% 血量，需回补给区解除虚弱", 14, WHITE, regular, 450)
	label(960, 627, "买活后获得满血，3 秒内无敌且无法开火", 14, WHITE, regular, 450)

func add_notice(system: bool, message: String, ok: bool) -> void:
	var log := system_messages if system else robot_messages
	var line := ""
	for character in message:
		var next := line + character
		if regular.get_string_size(next, HORIZONTAL_ALIGNMENT_LEFT, -1, 15).x > 412:
			log.append([line, ok])
			line = character
		else:
			line = next
	log.append([line, ok])
	while log.size() > 4:
		log.pop_front()
	queue_redraw()

func _draw_messages() -> void:
	for i in 2:
		var top := 570 + i * 132
		art("battlemessage_bg", 261, top + 62, 428, 124)
		art("battlemessage_tabsystem" if i == 0 else "battlemessage_tabrobots", 30.62, top + 40, 32, 80)
		var log := system_messages if i == 0 else robot_messages
		for j in log.size():
			label(261, top + 20 + j * 28, log[j][0], 15, WHITE if log[j][1] else ALERT,
				regular, 412, HORIZONTAL_ALIGNMENT_LEFT)

func register_kill(target: Node) -> void:
	_streak = _streak + 1 if MatchRules.elapsed_s - _last_kill <= 10.0 else 1
	_last_kill = MatchRules.elapsed_s
	_victim = target
	add_notice(true, "击败敌方 %d 号机器人" % Portraits.NUMBERS[target.archetype], true)

func _draw_kill(player: Node) -> void:
	art("message_green", 960, 260, 488, 66)
	label(960, 260, ["击杀", "双杀", "三杀"][mini(2, _streak - 1)], 23, ICE, bold)
	for r in [player, _victim]:
		var x := 850 if r == player else 1070
		draw_texture_rect(Portraits.portrait(r.team, r.archetype), Rect2(x - 38, 226, 76, 68), false)
		draw_circle(Vector2(x, 290), 13, RED if r.team == "red" else BLUE, true, -1, true)
		label(x, 290, str(Portraits.NUMBERS[r.archetype]), 16, WHITE, digits)
	art("message_kill", 1070, 260, 94, 94)

func map_point(position_3d: Vector3, rect := MAP) -> Vector2:
	var uv := Vector2(position_3d.x / GameConfig.ARENA_WIDTH, position_3d.z / GameConfig.ARENA_HEIGHT)
	return rect.position + uv.clamp(Vector2.ZERO, Vector2.ONE) * rect.size

func _draw_map(player: Node, robots: Array, rect := MAP) -> void:
	var zoom := rect.size.x / MAP.size.x
	var offset := LOWER_OFFSET if rect == MAP else Vector2.ZERO
	for layer in ["2026map", "2026年地图选手端小地图线全国赛"]:
		draw_texture_rect_region(sheet, rect, Regions.REGIONS[layer])
	art("red_map_base", rect.position.x + 34.4 * zoom, rect.get_center().y, 32 * zoom, 32 * zoom)
	art("blue_map_base", rect.position.x + 363.9 * zoom, rect.get_center().y, 32 * zoom, 32 * zoom)
	for r in robots:
		if is_instance_valid(r) and r.is_alive and r != player:
			_draw_marker(r, r.team, rect, zoom, offset)
	if is_instance_valid(player) and player.is_alive:
		_draw_marker(player, "self", rect, zoom, offset)
	if controls.marker_until > MatchRules.elapsed_s:
		var pt := rect.position + controls.marker * rect.size
		var kind: String = {"A":"attack", "B":"defense", "I":"warning"}.get(controls.marker_text, "custom")
		art("ic_fpv_map_cursor_" + kind + "_1", pt.x, pt.y, 22 * zoom, 22 * zoom)
		if kind == "custom":
			label(pt.x, pt.y, controls.marker_text, roundi(12 * zoom), WHITE, bold)

func _draw_marker(r: Node, prefix: String, rect: Rect2, zoom: float, offset: Vector2) -> void:
	var pt := map_point(r.global_position, rect)
	canvas_origin(pt + offset, -r.gimbal_yaw)
	art(prefix + "_map_arrow", 0, -5 * zoom, 32 * zoom, 32 * zoom)
	canvas_origin(offset)
	art(prefix + "_map_robot", pt.x, pt.y, 24 * zoom, 24 * zoom)
	var number: int = Portraits.NUMBERS[r.archetype]
	if number in [1, 7]:
		label(pt.x, pt.y, str(number), roundi(14 * zoom), WHITE, digits)
	else:
		art("map_robot_id_" + str(number), pt.x, pt.y, 24 * zoom, 24 * zoom)

func refresh_inputs() -> void:
	# 触发 remembers the last chord, while 控制 follows the vehicle. A held
	# Shift is not a spin command after focus loss, death or a panel change.
	queue_redraw()
	_control = ""
	_control_mouse = 0
	var player: Node = hud.controlled_robot
	if not is_instance_valid(player):
		return
	var keys := PackedStringArray()
	for key in _input_keys:
		if Input.is_key_pressed(key):
			keys.append(OS.get_keycode_string(key))
	if controls.panel == "map" and Input.is_key_pressed(controls.marker_key):
		var letter := OS.get_keycode_string(controls.marker_key)
		if not keys.has(letter):
			keys.append(letter)
	var buttons := int(Input.get_mouse_button_mask()) & (MOUSE_BUTTON_MASK_LEFT | MOUSE_BUTTON_MASK_RIGHT)
	if not keys.is_empty() or buttons != 0:
		_trigger = "   ".join(keys)
		_trigger_mouse = buttons
	if player.player_input_blocked or not player.is_alive:
		return
	keys.clear()
	if player.spin_top_enabled:
		keys.append("Shift")
	var leg_locked: bool = player.spin_top_enabled and player.cad_rig.leg
	for key in DRIVE_KEYS:
		if leg_locked and key in [KEY_W, KEY_A, KEY_S, KEY_D]:
			continue
		if Input.is_key_pressed(key):
			keys.append(OS.get_keycode_string(key))
	if player.cad_rig.leg and player.leg_returning:
		keys.append("X")
	if player.spec.can_jump and not player.spin_top_enabled and not player.leg_reversed and not player.leg_returning and Input.is_key_pressed(KEY_SPACE):
		keys.append("Space")
	_control = "   ".join(keys)
	if not player._wait_mouse_release:
		_control_mouse = buttons

func _draw_inputs() -> void:
	for i in 2:
		var y := 1023 + i * 34
		var buttons := _trigger_mouse if i == 0 else _control_mouse
		label(1482, y, "触发" if i == 0 else "控制", 10)
		art("gray_box" if i == 0 else "green_box", 1648, y, 300, 20)
		label(1648, y, _trigger if i == 0 else _control, 11, WHITE, regular, 292, HORIZONTAL_ALIGNMENT_LEFT)
		art("leftbutton_active" if buttons & MOUSE_BUTTON_MASK_LEFT else "leftbutton_inactive", 1817, y - 5, 5, 6.3)
		art("rightbutton_active" if buttons & MOUSE_BUTTON_MASK_RIGHT else "rightbutton_inactive", 1823, y - 5, 5, 6.3)
		art("roller_inactive", 1820, y - 4.5, 1.4, 3.5)
		art("mouse_tail", 1820, y + 3.1, 11.2, 9.8)
		art("mouse_roller", 1845, y, 3, 8)

func _draw_links() -> void:
	# Movie Maker is optional. Never imply the simulator is recording by default.
	var rec := Color("00ed09") if not Engine.get_write_movie_path().is_empty() else Color("ffffff65")
	draw_circle(Vector2(13.3, 14.3), 6.6, rec, true, -1, true)
	draw_circle(Vector2(31.2, 14.3), 6.6, rec, true, -1, true)
	label(55, 14.3, "REC", 14, rec, digits)
	label(72, 31.4, Time.get_datetime_string_from_system(false, true), 8,
		Color("ffffff80"), regular, 130, HORIZONTAL_ALIGNMENT_LEFT)
	var idle := Color("ffffff40")
	var online := Color("10d891ba")
	art("control_white@2x", 1807, 14, 14, 14, idle)
	art("client_white@2x", 1839, 14, 14, 14, online)
	art("customize_white@2x", 1875, 14, 14, 14, idle)
	art("camera_white", 1907, 14, 14, 14, idle)
	art("CustomClient@2x", 1875, 34, 14, 14, online)
	art("camera_USB_white", 1907, 34, 14, 14, idle)
	art("client_white@2x", 1875, 56, 14, 14, online)
	art("client_USB_white", 1907, 56, 14, 14, idle)
	art("client_white@2x", 1907, 76, 14, 14, WHITE)
	for pos in [Vector2(1823, 14), Vector2(1857, 14), Vector2(1891, 14), Vector2(1891, 34), Vector2(1891, 56)]:
		art("arrow_white_right@2x", pos.x, pos.y - 2, 9, 6, idle)
		art("arrow_white_left@2x", pos.x, pos.y + 2, 9, 6, idle)
