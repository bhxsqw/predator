extends Node3D
## 只在独立的无窗口测试场景内调用现有规则方法。计时单位为秒。
## CASE 输出依次为编号、检查项、实测值、预期值和结果。
const Robot = preload("res://scripts/robot_controller.gd")
var n := 0
var mismatches := 0
var a: Robot
var b: Robot
var c: Robot
var d: Robot

func vehicle(id: String, side: String, kind: String) -> Robot:
	var r := Robot.new()
	r.robot_id = id
	r.archetype = kind
	r.team = side
	add_child(r)
	r.set_physics_process(false)
	return r

# 复用装甲与车身。将时间和增益清零，血量上限在部分用例中设为 200 便于核算。
func fresh(list: Array) -> void:
	MatchRules.clear_robots()
	MatchRules.reset_match()
	for r in list:
		r.global_position = GameConfig.rm_to_godot(8, 5)
		r.is_alive = true
		r.hp = r.max_hp
		r.invuln_timer = 0
		r.buyback_boost_timer = 0
		r.buyback_gun_lock_timer = 0
		r.fire_cd = 0
		r._heat_tick_accum = 0
		r.stance = "mobile"
		r.stance_cd = 0
		r.weakened = false
		r.time_since_combat = 99
		r.heat = 0
		r.xp = 0
		r.level = 10 if r.archetype == 'tunnel_sentry' else 1
		r.buyback_count = 0
		r.remote_heal_cd = 0
		r.remote_heal_uses = 0
		r.ammo = 0
		r.ammo_delivery_s = 0
		r.tunnel_cooling_timer = 0
		r.crossing_def_timer = 0
		r.active_crossing_types.clear()
		MatchRules.register_robot(r)

func check(label: String, actual, expected) -> void:
	n += 1
	var ok: bool = (is_equal_approx(float(actual),float(expected)) if typeof(expected) == TYPE_FLOAT else actual == expected)
	if not ok:
		mismatches += 1
		push_error("%s   %s ≠ %s" % [label, actual, expected])
	print("CASE|",n,"|",label,"|",actual,"|",expected,"|",("OK" if ok else "DIFF"))

func _ready() -> void:
	seed(2027)
	MatchRules.set_physics_process(false)
	a = vehicle("red_a","red","tunnel_infantry")
	b = vehicle("red_b","red","leg_infantry")
	c = vehicle("blue_c","blue","tunnel_infantry")
	d = vehicle("red_d","red","tunnel_sentry")
	terrain()
	zones()
	more()
	print("DONE|", n, "|", mismatches)
	MatchRules.clear_robots()
	get_tree().quit(int(mismatches > 0))

func terrain() -> void:
	fresh([a,b])
	for r in [a,b]:
		r.global_position = GameConfig.rm_to_godot(9.314, 2.258, 0.155 if r == a else 0.56)
		r._check_tunnel_buff_crossing()
	check("只进隧道内部，冷却增益剩余秒数",a.tunnel_cooling_timer,0.0)
	check("轮腿腾空进入隧道投影，未过另一端，防御剩余秒数",b.crossing_def_timer,0.0)
	a._update_timers_and_heat(2)
	a._check_tunnel_buff_crossing()
	print("HOLD|cooling after 2s at same point=",a.tunnel_cooling_timer)
	fresh([a,b])
	for y in [1.65, 2.258, 3.18]:
		a.global_position = GameConfig.rm_to_godot(9.314,y,0.155 if y<3 else 0.0)
		a._check_tunnel_buff_crossing()
		if y < 3.0:
			MatchRules.elapsed_s += 0.5
			a._update_timers_and_heat(0.5)
	check("正常穿洞后，出口剩余约 120 秒",a.tunnel_cooling_timer>119.0 and a.tunnel_cooling_timer<=120.0,true)
	check("穿洞热量冷却倍率",a.get_effective_cooling_rate()/a.cooling_rate,1.5)
	check("首次穿洞所得经验",a.xp,300.0)
	for z in [0.0,0.33]:
		MatchRules.elapsed_s += 0.5
		a._update_timers_and_heat(0.5)
		a.global_position = GameConfig.rm_to_godot(8.80 if z == 0 else 10.75,7.5,z)
		a._check_tunnel_buff_crossing()
	check("穿洞再跨高地后的受伤倍率",a.get_effective_damage_mult(),0.50)
	check("上述组合的防御秒数",a.crossing_def_timer,30.0)
	a.heat = 50
	a.apply_damage(10000)
	check("战亡后穿洞冷却剩余秒数",a.tunnel_cooling_timer,0.0)
	check("战亡后跨越防御剩余秒数",a.crossing_def_timer,0.0)
	check("战亡时剩余热量",a.heat,0.0)
	a.respawn_now(true)
	check("买活后穿洞冷却剩余秒数",a.tunnel_cooling_timer,0.0)
	check("买活当刻是否处于虚弱状态",a.weakened,true)
	fresh([b])
	b.global_position = GameConfig.rm_to_godot(10.75,7.5,0.33)
	b._check_tunnel_buff_crossing()
	check("只进入上层判定范围，跨越防御剩余秒数",b.crossing_def_timer,0.0)
	b._update_timers_and_heat(30.01)
	b._check_tunnel_buff_crossing()
	check("持续满足上层坐标条件 30.01 秒，跨越防御剩余秒数",b.crossing_def_timer,0.0)

func zones() -> void:
	fresh([a,b,c,d])
	a.global_position = GameConfig.get_node_godot_pos("R_BASE") + Vector3(1.30,0,0)
	check("己方基地受伤倍率",a.get_effective_damage_mult(),0.5)
	a.global_position = GameConfig.rm_to_godot(8, 5)
	MatchRules._step_supply_and_outpost_heal(0.01)
	a._update_timers_and_heat(0.01)
	check("离开基地 0.01 秒，受伤倍率",a.get_effective_damage_mult(),0.5)
	# 独立测中央高地，不能带着上个测试仍有效的 2 秒基地防御瞬移过来。
	fresh([a,b,c,d])
	a.global_position = GameConfig.rm_to_godot(10.75,7.5,0.30)
	check("中央高地先进入方的受伤倍率",a.get_effective_damage_mult(),0.75)
	c.global_position = a.global_position + Vector3(0,0,0.65)
	check("另一方随后同点，先进入方的受伤倍率",a.get_effective_damage_mult(),0.75)
	check("另一方随后同点，后进入方的受伤倍率",c.get_effective_damage_mult(),1.0)
	fresh([a,b,c,d])
	MatchRules.territories.red_outpost.owner = "blue"
	MatchRules.team_state.red.base_min_hp = 4000
	MatchRules.team_state.red.base_hp = 4000
	a.global_position = GameConfig.get_node_godot_pos("R_FORTRESS")
	check("己方堡垒第一辆能否生效",MatchRules.is_at_own_active_fortress(a),true)
	b.global_position = a.global_position + Vector3(0.58,0,0)
	check("己方堡垒第二辆能否生效",MatchRules.is_at_own_active_fortress(b),false)
	check("堡垒储备弹量上限，基地已损失 6000", MatchRules.get_fortress_reserve_remaining("red"),500.0)
	check("堡垒附加冷却，基地已损失 6000", MatchRules.get_fortress_cooling_bonus("red"),75.0)
	fresh([d])
	MatchRules.territories.red_outpost.owner = "blue"
	MatchRules.team_state.red.base_min_hp = 4000
	MatchRules.team_state.red.base_hp = 4000
	MatchRules.rune_state.red.cooling = 3.0
	d.global_position = GameConfig.get_node_godot_pos("R_FORTRESS")
	d.stance = "defense"
	check("手册第 110 页例一，防御哨兵实际冷却每秒",d.get_effective_cooling_rate(),35.0)
	d.normal_stance_used.mobile = 170.0
	d.stance_cd = 0
	d.try_switch_stance("enh_mobile")
	d._update_timers_and_heat(15.0)
	check("强化移动耗尽回到的姿态", d.stance,"mobile")
	check("移动 170 秒再强化移动 15 秒，是否已经衰减",d.is_stance_decayed(),true)
	fresh([a,b])
	MatchRules.territories.blue_outpost.owner = "red"
	MatchRules.elapsed_s = 181
	a.global_position = GameConfig.get_node_godot_pos("B_FORTRESS")
	for i in 600: MatchRules._step_fortress_breach(0.01)
	a.apply_damage(9999)
	b.global_position = GameConfig.get_node_godot_pos("B_FORTRESS") + Vector3(0.6,0,0)
	for i in 410: MatchRules._step_fortress_breach(0.01)
	check("甲车占 6 秒阵亡，乙车再占 4.1 秒，是否开甲",MatchRules.team_state.blue.base_armor_open,false)
	fresh([a])
	MatchRules.territories.blue_outpost.owner = "red"
	MatchRules.elapsed_s = 181
	a.global_position = GameConfig.get_node_godot_pos("B_FORTRESS")
	for i in 600: MatchRules._step_fortress_breach(0.01)
	a.apply_damage(9999)
	for i in 310: MatchRules._step_fortress_breach(0.01)
	check("甲车占 6 秒阵亡，3.1 秒后剩余破甲进度",MatchRules.team_state.blue.fortress_breach_progress,0.0)

func more() -> void:
	var red_post := GameConfig.get_node_godot_pos("R_OUTPOST") + Vector3(0.66,0,0)
	var blue_high := GameConfig.rm_to_godot(17.25,7.5,0.30)
	fresh([a])
	a.global_position = blue_high
	for i in 50: MatchRules._step_territories(0.1)
	MatchRules._step_territories(0.001)
	check("占蓝方前哨阵地约 5 秒，控制方",MatchRules.territories.blue_outpost.owner,"red")
	var score: float = MatchRules.team_state.red.control
	MatchRules._step_territories(1.0)
	check("双前哨每秒控制度", MatchRules.team_state.red.control - score,1.0)
	a.global_position = GameConfig.rm_to_godot(8,5)
	for i in 80: MatchRules._step_territories(0.1)
	check("临时占领后撤空 8 秒，控制方",MatchRules.territories.blue_outpost.owner,"blue")
	fresh([a])
	a.global_position = GameConfig.get_node_godot_pos("B_BASE") + Vector3(-1.35,0,0)
	for i in 51: MatchRules._step_territories(0.1)
	check("前哨健在时红方独占蓝方基地增益点 5.1 秒，控制方", MatchRules.territories.blue_base.owner,"red")
	fresh([a])
	MatchRules.apply_armor_hit("blue_outpost","blue","outpost",0,1000,a.robot_id)
	for i in 55: MatchRules._step_territories(0.1)
	check("先击毁蓝前哨再无人守 5.5 秒，前哨血量", MatchRules.team_state.blue.outpost_hp,500.0)
	check("上项对应的前哨归属方", MatchRules.team_state.blue.outpost_owner,"red")
	fresh([a,c])
	c.global_position = blue_high
	MatchRules.apply_armor_hit("blue_outpost","blue","outpost",0,1000,a.robot_id)
	for i in 55: MatchRules._step_territories(0.1)
	check("蓝前哨被击毁后蓝方留守 5.5 秒，前哨血量", MatchRules.team_state.blue.outpost_hp,0.0)
	fresh([a])
	a.global_position = blue_high
	for i in 51: MatchRules._step_territories(0.1)
	MatchRules.apply_armor_hit("blue_outpost","blue","outpost",0,1000,a.robot_id)
	check("红方先临时占领再击毁蓝前哨，重建血量", MatchRules.team_state.blue.outpost_hp,500.0)
	check("上项对应的前哨归属方", MatchRules.team_state.blue.outpost_owner,"red")
	fresh([a,c])
	a.global_position = red_post
	c.global_position = GameConfig.rm_to_godot(10.73,7.5,0.3)
	a.max_hp = 200.0
	a.hp = 50.0
	MatchRules._step_territories(0.1)
	MatchRules._step_supply_and_outpost_heal(1.0)
	check("己方完全控制前哨，双方在不同点争夺，每秒回血",a.hp - 50,10.0)
	a.weakened = true
	MatchRules.team_state.red.outpost_buff_disabled_s = 20
	MatchRules._step_supply_and_outpost_heal(0.01)
	check("前哨增益被飞镖禁用时，虚弱是否仍在", a.weakened,true)
	fresh([a])
	a.global_position = red_post
	MatchRules.territories.red_outpost.owner = "blue"
	check("己方前哨被对方临时控制后能否买弹", MatchRules.is_at_legal_ammo_exchange_zone(a), false)
	a.weakened = true
	MatchRules._step_supply_and_outpost_heal(0.01)
	check("己方前哨被对方临时控制后，虚弱是否仍在",a.weakened,true)
	fresh([a])
	a.global_position = GameConfig.get_node_godot_pos("R_SUPPLY")
	a.max_hp = 200.0
	a.hp = 5
	MatchRules.elapsed_s = 239.0
	MatchRules._step_supply_and_outpost_heal(1.0)
	check("补给区 4 分钟前，每秒回血",a.hp - 5,20.0)
	MatchRules.elapsed_s = 240.1
	MatchRules._step_supply_and_outpost_heal(1.0)
	check("补给区 4 分钟后已脱战，每秒回血",a.hp - 25,50.0)
	a.time_since_combat = 5.9
	MatchRules._step_supply_and_outpost_heal(1.0)
	check("补给区 4 分钟后未脱战，每秒回血",a.hp - 75,20.0)
	# Advance beyond the previous supply card's two-second activation grace.
	a.global_position = GameConfig.rm_to_godot(8, 5)
	MatchRules.elapsed_s += 2.1
	MatchRules._step_territories(2.1)
	a.global_position = red_post
	a.time_since_combat = 6.1
	MatchRules._step_supply_and_outpost_heal(1.0)
	check("前哨 4 分钟后已脱战，每秒回血",a.hp - 95,25.0)
	MatchRules.team_state.red.base_hp = 6000.0
	a.time_since_combat = 0
	MatchRules._step_supply_and_outpost_heal(1.0)
	check("前哨未脱战、后勤系数 0.8，每秒回血",a.hp - 120,8.0)
	fresh([a])
	a.global_position = GameConfig.get_node_godot_pos("R_VANTAGE")
	check("己方制高点受伤倍率",a.get_effective_damage_mult(),0.50)
	check("己方制高点能否买弹",MatchRules.is_at_legal_ammo_exchange_zone(a),true)
	MatchRules._physics_process(0.01)
	a._check_tunnel_buff_crossing()
	check("首次到达己方制高点所得经验",a.xp,300.0)
	fresh([a])
	MatchRules.elapsed_s = 30
	a.hp = 40.0
	MatchRules.operator_action(a, "remote_heal")
	check("第 30 秒远程回血价格",800-MatchRules.team_state.red.gold,60.0)
	check("远程回血确认当刻血量，起始 40，上限 200",a.hp,40.0)
	a._update_timers_and_heat(6.01)
	check("远程回血确认后 6.01 秒血量",a.hp,160.0)
	check("确认后 6.01 秒，未满血、已脱战能否再次兑换",MatchRules.remote_available(a,"remote_heal"),true)
	fresh([a])
	MatchRules.operator_action(a, "remote_ammo")
	check("远程兑换 100 发 17 mm 价格",800-MatchRules.team_state.red.gold,150.0)
	a._update_timers_and_heat(5.99)
	check("远程补弹 5.99 秒时到账量",a.ammo,0)
	a._update_timers_and_heat(0.02)
	check("远程补弹 6.01 秒时到账量",a.ammo,100)
	fresh([d])
	d.global_position = GameConfig.get_node_godot_pos("R_SUPPLY")
	d.sentry_free_ammo_grants = 0
	d.sentry_free_ammo_bank = 0
	MatchRules.elapsed_s = 390
	MatchRules._step_supply_and_outpost_heal(0.01)
	check("哨兵空仓，比赛第 390 秒首次领取免费弹量",d.ammo,600)
	d.ammo = 0
	d.hp = 100
	check("哨兵可否在补给区主动用金币买弹",MatchRules.supply_limit(d)>0,true)
	check("哨兵可否远程买弹",MatchRules.remote_available(d,"remote_ammo"),true)
	check("哨兵可否通过操作入口远程回血",MatchRules.remote_available(d,"remote_heal"),true)
	fresh([a])
	MatchRules.elapsed_s = 300
	a.buyback_count = 2
	a.apply_damage(10000)
	check("第 300 秒战亡，已买活两次，初始复活读条",a.respawn_timer,80.0)
	a._update_timers_and_heat(1.0)
	check("区外一秒后剩余读条",a.respawn_timer,79.0)
	a.global_position = GameConfig.get_node_godot_pos("R_SUPPLY")
	a._update_timers_and_heat(1.0)
	check("再在补给区一秒后剩余读条",a.respawn_timer,75.0)
	a._update_timers_and_heat(19.0)
	a.respawn_now(false)
	check("免费复活血量，上限 200",a.hp,20.0)
	check("免费复活无敌秒数",a.invuln_timer,30.0)
	MatchRules._step_supply_and_outpost_heal(0.01)
	check("立即解除虚弱后剩余无敌秒数",a.invuln_timer,10.0)
	fresh([a])
	MatchRules.elapsed_s = 300
	MatchRules.team_state.red.base_hp = 6000
	a.buyback_count = 2
	a.apply_damage(10000)
	check("读条基数 80、后勤系数 0.8，复活读条",a.respawn_timer,100.0)
	fresh([a,b,c])
	check("17 mm 基础伤害配置",a.spec.bullet_damage,20.0)
	c.apply_damage(20.0)
	check("直接传入 20 伤害，150 血目标剩余血量", c.hp, c.max_hp-20.0)
	c.crossing_def_timer = 5
	c.active_crossing_types["highland"] = true
	MatchRules.rune_state.blue.defense = 0.25
	check("跨越和能量机关各 25% 防御，受伤倍率",c.get_effective_damage_mult(),0.75)
	var old_hp := c.hp
	c.apply_damage(10)
	check("应扣 7.5 血时最终扣血",old_hp-c.hp,8.0)
	MatchRules.team_state.red.radar_dbl_active_s = 30
	c.crossing_def_timer = 0.0
	MatchRules.rune_state.blue.defense = 0.0
	check("雷达双倍期间无标记目标的受伤倍率",c.get_effective_damage_mult(),1.0)
	fresh([b])
	b.heat = b.heat_limit
	b.ammo = 100
	b.fire_cd = 0
	b.try_fire(0)
	b._step_heat_settlement(0.11)
	check("超热后首次结算扣血量",b.max_hp - b.hp,0.0)
	b._update_timers_and_heat(0.08)
	check("超热后热量未清零，能否继续开火",b.try_fire(0),false)
	fresh([b,c])
	MatchRules.team_state.blue.tech_core_level = 2
	b.level = 2
	b.xp = 550
	c.level = 6
	c.hp = 1
	MatchRules.apply_armor_hit(c.robot_id, c.team, "robot", 0, 20, b.robot_id)
	check("手册第 90 页示例，2 级击毁 6 级的额外经验", b.xp - 550 - 4,540.0)
	fresh([a])
	MatchRules.team_state.red.control = 4
	MatchRules.team_state.blue.control = 3
	MatchRules.team_state.red.base_hp = 9999
	MatchRules.team_state.blue.total_damage = 1
	MatchRules._finish_match_by_timeout()
	check("红方多 1 控制度但基地血量低，胜方",MatchRules.winner_team,"red")
	fresh([a])
	MatchRules.team_state.red.total_damage = 2000
	MatchRules.team_state.blue.total_damage = 100
	MatchRules.team_state.red.base_hp = 9900
	MatchRules._finish_match_by_timeout()
	check("控制度相同、红方伤害高但基地血量低，胜方",MatchRules.winner_team,"red")
	fresh([a])
	for p in [Vector3(8.24,2.55,0.01),Vector3(8.24,1.68,0.21)]:
		a.global_position = GameConfig.rm_to_godot(p.x,p.y,p.z)
		MatchRules.elapsed_s += 0.55
		a._update_timers_and_heat(0.55)
		a._check_tunnel_buff_crossing()
	check("公路由低到高，防御秒数",a.crossing_def_timer,5.0)
	fresh([b])
	for p in [Vector3(12.88,0.57,0.2),Vector3(13.56,0.57,0.2),Vector3(14.45,0.57,0.2)]:
		b.global_position = GameConfig.rm_to_godot(p.x,p.y,p.z)
		MatchRules.elapsed_s += 0.4
		b._update_timers_and_heat(0.4)
		b._check_tunnel_buff_crossing()
	check("只采样隧道两端，跨越防御秒数",b.crossing_def_timer,30.0)
	fresh([a])
	a.global_position = GameConfig.get_node_godot_pos("B_FORTRESS")
	MatchRules.territories.blue_outpost.owner = "red"
	MatchRules.elapsed_s = 179.0
	check("第 179 秒能否破敌方堡垒",MatchRules.is_breaching_enemy_fortress(a),false)
	MatchRules.elapsed_s = 181.0
	check("破甲期间受伤倍率",a.get_effective_damage_mult(),2.0)
	MatchRules._step_fortress_breach(9.99)
	check("单车持续 9.99 秒是否展开",MatchRules.team_state.blue.base_armor_open,false)
	MatchRules._step_fortress_breach(0.02)
	check("单车持续 10.01 秒是否展开",MatchRules.team_state.blue.base_armor_open,true)
	check("展开后受伤倍率",a.get_effective_damage_mult(),1.0)
	MatchRules.apply_armor_hit("blue_base","blue","base",0,20.0,a.robot_id)
	check("无额外增益，展开后基地受到 20 点原始伤害时扣血",10000.0-MatchRules.team_state.blue.base_hp,20.0)
	fresh([a])
	a.global_position = GameConfig.get_node_godot_pos("R_BASE")+Vector3(2.45,0,0)
	check("距己方基地 2.45 米处买弹与防御资格是否一致",MatchRules.is_at_legal_ammo_exchange_zone(a)==MatchRules.is_at_own_base_buff(a),true)
	fresh([a])
	a.global_position = blue_high
	MatchRules._step_territories(4.0)
	a.global_position = GameConfig.rm_to_godot(20,4)
	for i in 12: MatchRules._step_territories(0.1)
	check("独占 4 秒后离区 1.2 秒，前哨阵地控制方", MatchRules.territories.blue_outpost.owner,"red")
	fresh([a,c])
	a.global_position = blue_high
	MatchRules._step_territories(2.5)
	c.global_position = GameConfig.get_node_godot_pos("B_OUTPOST") + Vector3(-0.6,0,0)
	MatchRules._step_territories(1.0)
	check("双方分别激活同阵地不同点，1 秒后进度",MatchRules.territories.blue_outpost.progress,2.5)
	fresh([a])
	MatchRules.territories.blue_base.owner = "red"
	MatchRules._step_territories(1.0)
	check("双基地每秒控制度",MatchRules.team_state.red.control,3.0)
	fresh([a,c])
	var dart: Dictionary = MatchRules.team_state.red
	MatchRules.elapsed_s = 85
	MatchRules.team_state.blue.dart_enabled = false
	dart.dart_win_start = [80,250]
	dart.dart_cur_win = 0
	dart.dart_fire_cd = 0.001
	dart.dart_accuracy = 1
	MatchRules._step_radar_vuln_and_darts(0.01)
	check("飞镖命中前哨的基础伤害",1000.0-MatchRules.team_state.blue.outpost_hp,1000.0)
	check("飞镖禁用增益是否约 30 秒，允许一帧偏差",absf(MatchRules.team_state.blue.outpost_buff_disabled_s-30.0) <= 0.01001,true)
	fresh([a])
	a.level = 5
	a.xp = 2200
	a.grant_xp(50)
	check("受装配上限限制停在 5 级后再得 50 经验，累计经验",a.xp,2200.0)
	fresh([a,c])
	var sh := preload("res://scripts/projectile.gd").new()
	add_child(sh)
	sh.set_physics_process(false)
	sh.team = a.team
	sh.shooter_id = a.robot_id
	sh.damage = a.spec.bullet_damage
	var plate := Area3D.new()
	add_child(plate)
	plate.set_meta("owner_id",c.robot_id)
	plate.set_meta("team",c.team)
	plate.set_meta("target_type","robot")
	plate.global_position = c.global_position + Vector3(0,0.13,0.24)
	var before := c.hp
	sh._validate_and_score_armor(plate,plate.global_position,Vector3.FORWARD*11.0)
	check("普通装甲法向速度 11 m/s，扣血量",before-c.hp,0.0)
	plate = plate.duplicate() as Area3D
	add_child(plate)
	plate.set_meta("plate_idx",1)
	before = c.hp
	sh._validate_and_score_armor(plate,plate.global_position,Vector3.FORWARD*25.0)
	check("普通装甲法向速度 25 m/s，扣血量",before-c.hp,20.0)
	before = c.hp
	sh._validate_and_score_armor(plate,plate.global_position,Vector3.FORWARD*25.0)
	check("同一装甲 50 ms 内再次命中，第二次扣血量",before-c.hp,0.0)
	fresh([a])
	for y in [1.65,2.258,3.18]:
		a.global_position = GameConfig.rm_to_godot(9.314,y,0.155 if y < 3 else 0.0)
		a._check_tunnel_buff_crossing()
		if y < 3.0:
			MatchRules.elapsed_s += 2.0
			a._update_timers_and_heat(2.0)
	check("穿洞总用时 4 秒，出口增益剩余秒数",a.tunnel_cooling_timer,0.0)
	fresh([a])
	MatchRules.operator_action(a, "rune")
	var s: Dictionary = MatchRules.rune_state.red
	check("单次开符窗口秒数",s.operator_until - MatchRules.elapsed_s,20.0)
	for i in 5:
		MatchRules.rune.hit("red",s.targets.front(),0.02)
		if i < 4:
			MatchRules.elapsed_s += 0.2
			MatchRules._step_energy_mechanism()
	check("小符持续秒数",s.buff_remaining_s,45.0)
	for total in range(5,11):
		fresh([a])
		MatchRules.elapsed_s = 181
		MatchRules._step_energy_mechanism()
		MatchRules.operator_action(a,"rune")
		s = MatchRules.rune_state.red
		for arm in 5:
			MatchRules.rune.hit("red",s.targets.front(),0.01)
			if arm < total - 5:
				MatchRules.rune.hit("red",s.targets.front(),0.01)
			else:
				MatchRules.elapsed_s += 1
				MatchRules._step_energy_mechanism()
			if arm < 4:
				MatchRules.elapsed_s += 0.2
				MatchRules._step_energy_mechanism()
		check("大符激活 %d 臂，持续秒数" % total,s.buff_remaining_s,[30.0,35.0,40.0,45.0,50.0,60.0][total-5])
