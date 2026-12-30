extends "res://scripts/operator_canvas.gd"
## All dimensions are in the coordinate system of the student client.
const Actions = preload("res://scripts/operator_controls.gd")
const DIM := Color("ffffff55")
const ENABLED := Color("37ed9b")
var controls: Actions

func _draw_exchange(r: Node) -> void:
	if not r.is_alive:
		return
	var heal := MatchRules.remote_available(r, "remote_heal")
	var rounds := MatchRules.remote_available(r, "remote_ammo")
	if not controls.pending.is_empty() and controls.panel == "remote":
		var ammo := controls.pending == "remote_ammo"
		var price := MatchRules.REMOTE_PRICE if ammo else MatchRules.get_remote_heal_cost()
		art("Supply_PopupBg", 960, 966, 300, 150)
		label(960, 942, "是否消耗 %d 金币" % price, 17)
		label(960, 967, "兑换 100 发 17mm 弹丸？" if ammo else "6 秒后回血（受后勤系数影响）？", 17)
		label(899, 1001, "Y  确定", 16, ENABLED, bold)
		label(1021, 1001, "N  取消", 16, ALERT, bold)
		return
	var tip := "不满足远程兑换条件"
	art("exchange_2", 960, 956, 330, 190)
	art("exchange_1", 960, 1024, 330, 54)
	if controls.panel == "remote":
		tip = '按 "H" 关闭远程兑换面板'
		var items := [
			[860, "guardctrl_Blood", "60%血量", heal],
			[956, "guardctrl_17mm", "17mm弹丸", rounds],
			[1053, "golf_bullet_icon_42", "42mm弹丸", false]]
		for i in items.size():
			var item: Array = items[i]
			var x: int = item[0]
			var color := WHITE if item[3] else DIM
			art(item[1], x, 901, 34, 34, color)
			label(x, 933, item[2], 14, color)
			draw_rect(Rect2(x - 32, 955, 64, 24), Color("0000005c"))
			label(x, 967, "CTRL + %d" % (i + 1), 11, ENABLED if item[3] else DIM)
	else:
		var available := heal or rounds
		art("exchange_h_able" if available else "exchange_h_unable", 960, 948, 64, 64)
		label(960, 948, "H", 20, WHITE if available else DIM, bold)
		if r.remote_heal_cd > 0:
			tip = "远程回血  %.1f 秒后生效" % r.remote_heal_cd
		elif r.ammo_delivery_s > 0:
			tip = "远程补给  %.1f 秒后生效" % r.ammo_delivery_s
		elif available:
			tip = '按 "H" 打开远程兑换面板'
	label(960, 1029, tip, 14, ICE)

func _draw_rune(r: Node) -> void:
	if not r.is_alive or not MatchRules.match_running:
		return
	var rs: Dictionary = MatchRules.rune_state[r.team]
	var available := MatchRules.can_open_rune(r)
	var active := MatchRules.operator_rune_open(r.team)
	if not available and not active:
		return
	var large: bool = rs.window_type == "large"
	var title := "大能量机关" if large else "小能量机关"
	var hint := "长按开启%s（%d）" % [title, rs.chances]
	if active:
		var remaining := ceili(float(rs.operator_until) - MatchRules.elapsed_s)
		var count := int(rs.lit_count) + int(rs.first_hit >= 0)
		hint = "%s %ds   %d/5%s" % ["大符" if large else "小符", remaining, count, "组" if large else "靶"]
		if large and rs.hits > 0:
			hint += "  均%.1f环" % (float(rs.ring_total) / rs.hits)
	draw_rect(Rect2(0, 190, 287, 54), Color("00000066"))
	art("key_able" if available else "key_unable", 43, 217, 48, 48)
	label(43, 217, "F", 20, WHITE if available else DIM, bold)
	label(176, 217, hint, 14, WHITE, regular, 218, HORIZONTAL_ALIGNMENT_LEFT)
	if controls.rune_hold >= 0.0:
		draw_arc(Vector2(43, 217), 19, -PI/2, -PI/2 + TAU * controls.rune_hold / Actions.RUNE_HOLD, 36, ICE, 3, true)

func _draw_supply(r: Node) -> void:
	var infantry := controls.panel == "supply"
	var compatible: bool = infantry == (r.archetype != "hero")
	var limit := MatchRules.supply_limit(r) if compatible else 0
	var color := WHITE if limit > 0 else DIM
	art("supply_bg2024", 960, 540, 676.8, 396)
	art("supply_bgmiddle2024", 960, 540, 633.6, 244.8)
	label(830, 394, ("17" if infantry else "42") + "mm弹丸补给面板", 21, WHITE, bold, 314, HORIZONTAL_ALIGNMENT_LEFT)
	label(960, 473, "已有 / 可兑换允许发弹量", 17)
	if limit > 0:
		label(960, 509, "%d / %d" % [r.ammo, limit], 28, WHITE, digits)
	else:
		var reason := "未在补给区"
		if not compatible:
			reason = "请按 I 兑换 42mm 弹丸" if infantry else "未安装 42mm 发射机构"
		elif r.archetype == "tunnel_sentry":
			reason = "哨兵可在己方补给区领取免费弹丸"
		elif int(MatchRules.team_state[r.team].gold) < 10 * MatchRules.round_cost(r):
			reason = "金币不足，无法兑换"
		elif MatchRules.ammo_room(r) < 10:
			reason = "已达到全队兑换上限"
		label(960, 507, reason, 17, ALERT)
	art("supply_show2024", 960, 586, 137, 86, color)
	label(960, 586, str(controls.quantity), 22, color, digits)
	for i in Actions.STEPS.size():
		var rect := controls.step_rect(i)
		var key := "supply_number2024"
		if i == 0:
			key = "supply_leftnumber2024"
		elif i == 7:
			key = "supply_rightnumber2024"
		var pt := rect.get_center()
		art(key, pt.x, pt.y, rect.size.x, rect.size.y, color)
		if rect.has_point(controls.cursor) and limit > 0 and controls.pending.is_empty():
			draw_rect(rect, Color("a2e5ef33"))
		label(pt.x, pt.y, "%+d" % Actions.STEPS[i], 16, color, bold)
	var ok := WHITE if controls.quantity > 0 and controls.quantity <= limit else DIM
	var confirm := Actions.CONFIRM
	art("supply_OK2024", 960, confirm.get_center().y, confirm.size.x, confirm.size.y, ok)
	label(960, confirm.get_center().y, "确定", 16, ok, bold)
	if controls.pending == "buy_ammo":
		art("Supply_PopupBg", 960, 540, 293, 198)
		label(960, 504, "此次兑换将消耗 %d 金币，" % (controls.quantity * MatchRules.round_cost(r)), 17)
		label(960, 530, "请确认是否兑换", 17)
		for rect: Rect2 in [Actions.YES, Actions.NO]:
			var pt := rect.get_center()
			draw_rect(rect, Color("37545a") if rect.has_point(controls.cursor) else Color("1d282e"))
			draw_rect(rect, Color("67969e"), false, 1)
			label(pt.x, pt.y, "是" if rect == Actions.YES else "否", 15, WHITE, bold)

func _draw_help() -> void:
	art("Boards-Help", 960, 540, 940, 432)
	label(598, 372, "帮助提示", 21, WHITE, bold)
	var rows := [
		["P", 48, "设置面板，可调整灵敏度、视角与自瞄", "Shift  按住小陀螺，松开停止　Space  跳跃"],
		["Tilde", 48, "查看本次复活后的受伤统计和模块状态", "M  大地图　A 攻击 / B 防御 / I 警戒"],
		["Tab", 74, "查看双方血量、等级、功率与热量上限", "F1  立即复活　Y  免费复活　长按 F 开启机关"],
		["O_I", 80, "补给区补弹，步兵 O / 英雄 I", "H  远程兑换　Ctrl+1 回血 / Ctrl+2 补弹"]]
	for i in rows.size():
		var x := 553 if i % 2 == 0 else 1025
		var y := 440 if i < 2 else 598
		var item: Array = rows[i]
		art("KeyboardTips-" + item[0], x + item[1] * 0.5, y, item[1], 48)
		for j in 2:
			label(x + 203, y + 48 + j * 26, item[2 + j], 16, WHITE, regular, 406, HORIZONTAL_ALIGNMENT_LEFT)
	label(960, 704, "轮腿  X 回正车头　R 站高 / 降低　正向可跳跃和上阶　Q 打符　E 打车　左键射击　右键自瞄", 16, WHITE, bold, 840)
	label(960, 730, "WASD 移动　1–6 哨兵姿态　V 视角　F3 观战　F8 单机换车", 15, ICE, regular, 840)

func _draw_scores(player: Node, lineups: Dictionary) -> void:
	art("tab_background", 960, 558, 1480, 836)
	art("tab_header_hurt", 960, 270, 500, 66)
	for team: String in ["red", "blue"]:
		var red := team == "red"
		var slots: Dictionary = lineups[team]
		var x := 349 if red else 1025
		var total := 0
		var numbers := slots.keys()
		numbers.sort()
		for n in numbers:
			total += ceili(slots[n].hp)
		label(866 if red else 1054, 270, str(roundi(MatchRules.team_state[team].total_damage)), 32, RED if red else BLUE, digits)
		if team == player.team:
			label(539 if red else 1366, 270, "己方机器人剩余血量    %d" % total, 17, WHITE, bold)
		art(team + "_tab_bar", x + 269, 400, 660, 24)
		for entry in [[0,"#"], [160,"机器人状态"], [277,"功率上限"], [372,"热量上限"], [462,"热量冷却"], [552,"初速上限"]]:
			label(x + entry[0], 370, entry[1], 15)
		for i in mini(6, numbers.size()):
			var r: Node = slots[numbers[i]]
			var y := 449 + i * 84
			var sentry: bool = r.archetype == "tunnel_sentry"
			var prefix := team + "_tab_"
			draw_rect(Rect2(x - 51, y - 40, 640, 80), Color("ffffff0b"))
			draw_rect(Rect2(x - 51, y - 40, 640, 80), Color("ffffff20"), false, 1)
			label(x, y, str(numbers[i]), 16, WHITE, digits)
			art(prefix + ("guard" if sentry else "infantry") + ("" if r.is_alive else "_dead"), x + 60, y, 80, 80)
			label(x + 160, y - 24, "哨兵" if sentry else ("英雄" if r.archetype == "hero" else "Lv.%d  步兵" % r.level), 13, WHITE, bold)
			art("tab_blood_bg", x + 160, y, 120, 28)
			meter(prefix + "blood", x + 160, y, 120, 28, r.hp / r.max_hp)
			label(x + 160, y + 21, "%d / %d" % [ceili(r.hp), r.max_hp] if r.is_alive else "已阵亡", 12)
			var known: bool = r.team == player.team or r.is_alive
			var power := str(roundi(r.chassis_power_limit()))
			for stat in [[277, power], [372, roundi(r.heat_limit)], [462, roundi(r.get_effective_cooling_rate())], [552, roundi(r.spec.bullet_speed)]]:
				label(x + stat[0], y, str(stat[1]) if known else "–", 18, WHITE, digits)

func _draw_damage(r: Node) -> void:
	draw_rect(Rect2(0, 217, 378, 742), Color("08090be8"))
	label(74, 253, "伤害面板", 22, WHITE, bold)
	var total: float = r.damage_received + r.other_damage_received
	var sources := [["弹丸伤害", r.damage_received], ["其他伤害", r.other_damage_received]]
	for i in sources.size():
		var y := 310 + 41 * i
		var amount: float = sources[i][1]
		if i == 0:
			art("guardctrl_17mm", 32, y, 24, 24)
		else:
			draw_circle(Vector2(32, y), 8, ALERT)
		label(136, y, sources[i][0], 17, WHITE, regular, 176, HORIZONTAL_ALIGNMENT_LEFT)
		label(286, y, "%d   |   %d%%" % [roundi(amount), roundi(amount * 100 / maxf(0.01, total))], 16)
	label(189, 564, "本次生命累计受伤    %d" % roundi(total), 17, ICE)
	draw_line(Vector2(14, 607), Vector2(364, 607), DIM)
	label(74, 650, "模块状态", 22, WHITE, bold)
	var modules := [["底盘", r.is_alive], ["云台", r.is_alive and r.tunnel_fold_state == "normal"],
		["17mm 电源", r.is_alive and not r.weakened and r.buyback_gun_lock_timer <= 0], ["弹舱", r.ammo > 0],
		["热量", not r.overheat_active and not r.permanent_gun_lock], ["图传", not r.overheat_active]]
	for i in modules.size():
		var pt := Vector2(101 + 175 * (i % 2), 709 + 52 * (i / 2))
		draw_rect(Rect2(pt - Vector2(77, 20), Vector2(154, 40)), ENABLED if modules[i][1] else ALERT, false, 1)
		label(pt.x, pt.y, modules[i][0], 16)
	label(189, 921, "按住 ~ 键显示此面板", 14, ICE)
