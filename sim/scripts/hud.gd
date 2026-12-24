extends CanvasLayer
## Broadcast overlay. All input stays with the match, including when help is visible.

const INK := Color("0a131eea")
const LINE := Color("8096a543")
const TEXT := Color("f4f5f0")
const MUTED := Color("b5c4ce")
const MINT := Color("63f0c6")
const RED := Color("ff646b")
const BLUE := Color("54aaff")
const HEAT := Color("ffbc69")
const MAP_SIZE := Vector2(252, 135)
const MAP_COLORS := {
	"deck": Color("304855"), "highland": Color("425d66"), "step": Color("66838d"),
	"wall": Color("82939b"), "ramp": Color("557681"), "tunnel": Color("b79962"),
	"fortress": Color("67818c"), "road": Color("435862"), "vantage": Color("687e8c"),
}
const HELP_ROWS := [
	["WASD", "移动", "鼠标 / 方向键", "云台"],
	["左键", "开火射击", "按住右键", "自瞄锁定"],
	["Space", "轮腿跳跃", "Q", "小陀螺"],
	["B", "买弹(+100发)", "R", "阵亡买活"],
	["G", "远程回血", "V", "切换视角"],
	["F3", "自由观战", "F4", "显示 56 节点"],
	["1–6", "哨兵姿态", "Tab", "单机换车"],
	["Esc", "释放鼠标", "F2 / F11", "设置 / 全屏"],
]

var controlled_robot: Node = null
var is_ob_mode: bool = false
var hit_flash_timer: float = 0.0
var toast_text: String = ""
var toast_ok: bool = true
var toast_timer: float = 0.0

var score: Control
var perf_ctrl: Control
var status: Control
var reticle_ctrl: Control
var death_ctrl: Control
var toast_ctrl: Control
var help_panel: Control
var minimap_ctrl: Control
var map_background: Control
var regular := SystemFont.new()
var bold := SystemFont.new()
var _panel_style := StyleBoxFlat.new()
var _key_style := StyleBoxFlat.new()
var _previous_score: Array = []
var _previous_stats: Array = []
var _perf_accum: float = 0.0
var _perf_text: String = ""

func _ready() -> void:
	var chinese := SystemFont.new()
	chinese.font_names = PackedStringArray(["Noto Sans CJK SC", "Microsoft YaHei", "PingFang SC"])
	chinese.font_weight = 500
	var chinese_bold := SystemFont.new()
	chinese_bold.font_names = chinese.font_names
	chinese_bold.font_weight = 700
	regular.font_names = PackedStringArray(["Lato", "Segoe UI", "Noto Sans"])
	regular.fallbacks = [chinese]
	bold.fallbacks = [chinese_bold]
	bold.font_names = regular.font_names
	bold.font_weight = 800
	_panel_style.bg_color = INK
	_panel_style.border_color = LINE
	_panel_style.set_border_width_all(1)
	_panel_style.set_corner_radius_all(7)
	_panel_style.shadow_color = Color(0, 0, 0, 0.2)
	_panel_style.shadow_size = 5
	_key_style.bg_color = Color("253542")
	_key_style.set_corner_radius_all(3)
	score = _control("Score", Vector2(0.5, 0), Rect2(-386, 18, 772, 64), _draw_score)
	perf_ctrl = _control("Perf", Vector2(0, 0), Rect2(22, 18, 250, 32), _draw_perf)
	status = _control("Status", Vector2(0, 1), Rect2(22, -203, 396, 181), _draw_status)
	help_panel = _control("Help", Vector2.ONE, Rect2(-356, -260, 334, 238), _draw_help)
	map_background = _control("Field", Vector2(1, 0), Rect2(-294, 22, 272, 155), _draw_field)
	minimap_ctrl = _control("Markers", Vector2(1, 0), Rect2(Vector2(-284, 32), MAP_SIZE), _draw_minimap)
	reticle_ctrl = _control("Reticle", Vector2.ZERO, Rect2(), _draw_reticle)
	reticle_ctrl.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	death_ctrl = _control("DeathBanner", Vector2(0.5, 0.5), Rect2(-245, -72, 490, 144), _draw_death_banner)
	toast_ctrl = _control("EconToast", Vector2(0.5, 0), Rect2(-220, 92, 440, 38), _draw_toast)
	get_viewport().size_changed.connect(_layout)
	_layout()
	MatchRules.hit_event.connect(_on_hit_event)
	MatchRules.econ_notice.connect(_on_econ_notice)

func _on_hit_event(_target_id: String, attacker_id: String, _dmg: float, _ttype: String) -> void:
	if is_instance_valid(controlled_robot) and attacker_id == controlled_robot.robot_id:
		hit_flash_timer = 0.16

func _on_econ_notice(rid: String, msg: String, ok: bool) -> void:
	if rid == "" or (is_instance_valid(controlled_robot) and rid == controlled_robot.robot_id):
		toast_text = msg
		toast_ok = ok
		toast_timer = 3.2 if rid == "" else 2.6
		toast_ctrl.queue_redraw()

func _control(title: String, anchor: Vector2, rect: Rect2, painter: Callable) -> Control:
	var ctrl := Control.new()
	ctrl.name = title
	ctrl.mouse_filter = Control.MOUSE_FILTER_IGNORE
	ctrl.anchor_left = anchor.x
	ctrl.anchor_right = anchor.x
	ctrl.anchor_top = anchor.y
	ctrl.anchor_bottom = anchor.y
	ctrl.offset_left = rect.position.x
	ctrl.offset_top = rect.position.y
	ctrl.offset_right = rect.end.x
	ctrl.offset_bottom = rect.end.y
	ctrl.draw.connect(painter)
	add_child(ctrl)
	return ctrl

func _layout() -> void:
	# Drop the map below the team banner on narrow windows.
	var viewport_size := get_viewport().get_visible_rect().size
	var map_top := 22.0 if viewport_size.x >= 1380.0 else 96.0
	map_background.offset_top = map_top
	map_background.offset_bottom = map_top + 155.0
	minimap_ctrl.offset_top = map_top + 10.0
	minimap_ctrl.offset_bottom = map_top + 10.0 + MAP_SIZE.y

func toggle_help() -> void:
	help_panel.visible = not help_panel.visible

func _process(delta: float) -> void:
	if hit_flash_timer > 0.0:
		hit_flash_timer = maxf(0.0, hit_flash_timer - delta)
	if toast_timer > 0.0:
		toast_timer = maxf(0.0, toast_timer - delta)
		toast_ctrl.queue_redraw()
	if not visible:
		return

	var remaining := int(maxf(0.0, MatchRules.duration_s - MatchRules.elapsed_s))
	var values := [remaining]
	for team in ["red", "blue"]:
		var state: Dictionary = MatchRules.team_state[team]
		values.append_array([int(state.base_hp), int(state.outpost_hp), "%.0f" % state.control, int(state.gold), int(state.get("tech_core_level", 0)), 1 if bool(state.get("info_wave_fresh", false)) else 0])
	if values != _previous_score:
		_previous_score = values
		score.queue_redraw()

	var stats: Array = []
	if not is_ob_mode and is_instance_valid(controlled_robot):
		var r := controlled_robot
		stats = [r.robot_id, r.archetype, r.first_person, r.is_alive, r.weakened, int(ceil(r.respawn_timer)), int(ceil(r.invuln_timer)), int(ceil(r.buyback_gun_lock_timer * 2.0)),
			r.hp, r.max_hp, r.heat, r.heat_limit, r.overheat_active, r.ammo, int(r.level), int(r.xp),
			r.spin_top_enabled, r.tunnel_fold_state, roundf(r.tunnel_cooling_timer), r.active_crossing_types.size() >= 2,
			r.crossing_def_timer > 0.0, r.auto_aim_active, r.ext_aim_valid or r._player_builtin_aim_locked]
		if r.archetype == "tunnel_sentry":
			stats.append_array([r.stance, r.stance_cd, r.is_stance_decayed(), int(r.sentry_free_ammo_bank), r.enh_budgets.enh_mobile, r.enh_budgets.enh_attack, r.enh_budgets.enh_defense])
	if stats != _previous_stats:
		_previous_stats = stats
		status.queue_redraw()
	death_ctrl.queue_redraw()
	reticle_ctrl.queue_redraw()
	minimap_ctrl.queue_redraw()

	_perf_accum += delta
	if _perf_accum >= 0.25:
		_perf_accum = 0.0
		var fps := int(round(Engine.get_frames_per_second()))
		var phys_hz := Engine.physics_ticks_per_second
		var aim_mode := "GPU·SHM" if ClassDB.class_exists("RmucNative") else "TCP"
		var next_perf := "%d FPS   |   %d Hz   |   %s" % [fps, phys_hz, aim_mode]
		if next_perf != _perf_text:
			_perf_text = next_perf
			perf_ctrl.queue_redraw()

# Baseline coordinates make the Chinese captions and tabular figures share a grid.
func _text(ctrl: Control, x: float, y: float, value: String, px: int, color: Color = TEXT,
		strong: bool = false, width: float = -1, align: HorizontalAlignment = HORIZONTAL_ALIGNMENT_LEFT) -> void:
	ctrl.draw_string(bold if strong else regular, Vector2(x, y), value, align, width, px, color)

func _center(ctrl: Control, x: float, y: float, width: float, value: String, px: int, color: Color, strong := false) -> void:
	_text(ctrl, x, y, value, px, color, strong, width, HORIZONTAL_ALIGNMENT_CENTER)

func _draw_perf() -> void:
	if _perf_text == "":
		return
	perf_ctrl.draw_style_box(_panel_style, Rect2(Vector2.ZERO, perf_ctrl.size))
	_center(perf_ctrl, 0, 21, perf_ctrl.size.x, _perf_text, 13, MINT, true)

func _draw_score() -> void:
	if _previous_score.is_empty():
		return
	score.draw_style_box(_panel_style, Rect2(0, 0, 772, 58))
	for side in range(2):
		var accent := RED if side == 0 else BLUE
		var offset := 1 + side * 6
		var anchor := 0 if side == 0 else 772
		var direction := 1 if side == 0 else -1
		var badge_x := 0 if side == 0 else 708
		score.draw_rect(Rect2(badge_x + 3, 3, 58, 52), Color(accent, 0.13))
		_center(score, badge_x, 26, 64, "RED" if side == 0 else "BLUE", 14, accent, true)
		var tc_tag := "核%d%s" % [int(_previous_score[offset + 4]), "·波" if int(_previous_score[offset + 5]) > 0 else ""]
		_center(score, badge_x, 45, 64, tc_tag, 11, MINT if int(_previous_score[offset + 5]) > 0 else TEXT, true)
		score.draw_line(Vector2(anchor + 6 * direction, 1), Vector2(anchor + 325 * direction, 1), accent, 2)
		var labels := ["基地", "前哨", "控制", "金币"]
		for i in range(4):
			var x := anchor + direction * (99 + 65 * i) - 32
			_center(score, x, 21, 64, labels[i], 12, MUTED)
			_center(score, x, 44, 64, str(_previous_score[offset + i]), 18, TEXT, true)
	score.draw_colored_polygon(PackedVector2Array([
		Vector2(322, 0), Vector2(450, 0), Vector2(440, 64), Vector2(332, 64)
	]), Color("172d36"))
	score.draw_line(Vector2(332, 63), Vector2(440, 63), MINT, 2)
	var remaining: int = _previous_score[0]
	_center(score, 322, 43, 128, "%02d:%02d" % [int(remaining / 60.0), remaining % 60], 32, MINT, true)

func _draw_status() -> void:
	if is_ob_mode or not is_instance_valid(controlled_robot):
		status.draw_style_box(_panel_style, Rect2(0, 104, 360, 77))
		_text(status, 17, 135, "自由观战", 19, TEXT, true)
		_text(status, 108, 135, "OB", 14, MINT, true)
		var hint := "F2 返回大厅" if NetworkManager.is_lan_active and not is_instance_valid(controlled_robot) else "F3 返回控车"
		_text(status, 17, 162, "WASD + E/C 飞行    鼠标转向    %s    F11 全屏" % hint, 13, MUTED)
		return
	var r := controlled_robot
	var sentry: bool = r.archetype == "tunnel_sentry"
	var y := 0 if sentry else 27
	status.draw_style_box(_panel_style, Rect2(0, y, 396, 181 - y))
	var label := str(GameConfig.ARCHETYPES[r.archetype].label).get_slice(" ", 0)
	if not sentry:
		label += " Lv.%d" % int(r.level)
	_text(status, 16, y + 29, label, 18, TEXT, true)
	# LAN IDs repeat the vehicle name which is already shown in the heading.
	var unit_id := str(r.robot_id).trim_suffix("_" + str(r.archetype))
	_text(status, 104, y + 28, unit_id, 14, MUTED, false, 165)
	_text(status, 270, y + 28, "FPV  第一人称" if r.first_person else "TPV  第三人称", 13, MINT, true, 110, HORIZONTAL_ALIGNMENT_RIGHT)
	status.draw_line(Vector2(16, y + 41), Vector2(380, y + 41), LINE)
	_bar(y + 63, "生命", r.hp, r.max_hp, MINT)
	var cool_s: float = r.get_effective_cooling_rate() if r.has_method("get_effective_cooling_rate") else float(r.cooling_rate)
	var cool_tag := "0热" if (sentry and r.stance == "enh_attack") else ("-%d/s" % int(round(cool_s)))
	_bar(y + 88, "过热!" if r.overheat_active else "热量", r.heat, r.heat_limit, RED if r.overheat_active else HEAT, cool_tag)
	_center(status, 307, y + 61, 83, "弹量", 12, MUTED)
	_center(status, 307, y + 87, 83, str(r.ammo), 23, TEXT, true)
	var bonus := "50% 连击" if r.active_crossing_types.size() >= 2 else ("25% 跨越" if r.crossing_def_timer > 0.0 else "无")
	var aim_locked: bool = r.auto_aim_active and (r.ext_aim_valid or r._player_builtin_aim_locked)
	var mode := "锁定" if aim_locked else ("搜敌" if r.auto_aim_active else "待机")
	var shield_txt := ("   · 买活无敌禁开火 %.1fs" % r.buyback_gun_lock_timer) if r.buyback_gun_lock_timer > 0.1 else (("   · 无敌 %.0fs" % r.invuln_timer) if r.invuln_timer > 0.1 else "")
	var spin_txt := "折叠过洞" if r.tunnel_fold_state != "normal" else ("开" if r.spin_top_enabled else "关")
	_text(status, 16, y + 116, "底盘 %s     隧道冷却 %.0fs     增益 %s" % [spin_txt, r.tunnel_cooling_timer, bonus], 14, MUTED)
	_text(status, 16, y + 139, "右键自瞄  %s%s     [B]买弹 [G]回血" % [mode, shield_txt], 13, MINT if aim_locked else MUTED)
	if sentry:
		var dec_tag := "[衰减]" if r.is_stance_decayed() else ""
		_text(status, 16, 164, "姿态 %s%s CD%.1f  弹库%d  强化 M%.0f A%.0f D%.0f" % [
			r.stance, dec_tag, r.stance_cd, int(r.sentry_free_ammo_bank), r.enh_budgets.enh_mobile, r.enh_budgets.enh_attack, r.enh_budgets.enh_defense], 13, HEAT if dec_tag != "" else MUTED)

func _bar(y: int, caption: String, value: float, maximum: float, color: Color, suffix: String = "") -> void:
	_text(status, 16, y, caption, 13, MUTED)
	status.draw_rect(Rect2(56, y - 9, 134, 7), Color("324450"))
	status.draw_rect(Rect2(56, y - 9, 134 * clampf(value / maxf(maximum, 0.001), 0, 1), 7), color)
	var txt := "%d/%d" % [int(value), int(maximum)]
	if suffix != "":
		txt += " (%s)" % suffix
	_text(status, 198, y, txt, 13, TEXT, true)

func _draw_help() -> void:
	help_panel.draw_style_box(_panel_style, Rect2(Vector2.ZERO, help_panel.size))
	_text(help_panel, 16, 26, "操作说明", 15, TEXT, true)
	_text(help_panel, 267, 26, "H  隐藏", 13, MINT, true)
	help_panel.draw_line(Vector2(16, 36), Vector2(318, 36), LINE)
	for i in range(HELP_ROWS.size()):
		var row: Array = HELP_ROWS[i]
		var y := 45 + i * 23
		for col in range(2):
			var x := 16 if col == 0 else 160
			var width := 50 if col == 0 else 83
			help_panel.draw_style_box(_key_style, Rect2(x, y, width, 19))
			_center(help_panel, x, y + 14, width, row[col * 2], 12, TEXT, true)
			_text(help_panel, x + width + 9, y + 14, row[col * 2 + 1], 13, MUTED)

func _draw_field() -> void:
	map_background.draw_style_box(_panel_style, Rect2(Vector2.ZERO, map_background.size))
	var origin := Vector2(10, 10)
	map_background.draw_rect(Rect2(origin, MAP_SIZE), Color("182935"))
	var arena := get_node_or_null("../Arena")
	if is_instance_valid(arena):
		for shape in arena.get_meta("map_shapes", []):
			var points := PackedVector2Array()
			for point in shape.points:
				points.append(origin + Vector2(point.x, GameConfig.ARENA_HEIGHT - point.y) * MAP_SIZE / Vector2(GameConfig.ARENA_WIDTH, GameConfig.ARENA_HEIGHT))
			if points.size() >= 3:
				map_background.draw_colored_polygon(points, MAP_COLORS.get(shape.kind, MAP_COLORS.deck))
	for i in range(1, 7):
		var pos := origin + Vector2(i * MAP_SIZE.x / 7.0, 0)
		map_background.draw_line(pos, pos + Vector2(0, MAP_SIZE.y), Color(1, 1, 1, 0.06))
	for i in range(1, 4):
		var pos := origin + Vector2(0, i * MAP_SIZE.y / 4.0)
		map_background.draw_line(pos, pos + Vector2(MAP_SIZE.x, 0), Color(1, 1, 1, 0.06))
	map_background.draw_rect(Rect2(origin, MAP_SIZE), LINE, false, 1)
	for edge in [0, 1]:
		var pos := origin + Vector2(MAP_SIZE.x * edge, 0)
		map_background.draw_line(pos, pos + Vector2(0, MAP_SIZE.y), RED if edge == 0 else BLUE, 2)

func _draw_death_banner() -> void:
	if MatchRules.match_finished:
		death_ctrl.draw_style_box(_panel_style, Rect2(Vector2.ZERO, death_ctrl.size))
		var w_team: String = MatchRules.winner_team
		var w_col := RED if w_team == "red" else (BLUE if w_team == "blue" else MINT)
		var title := "红方胜利！" if w_team == "red" else ("蓝方胜利！" if w_team == "blue" else "比赛平局")
		death_ctrl.draw_line(Vector2(14, 2), Vector2(death_ctrl.size.x - 14, 2), w_col, 3.0)
		_center(death_ctrl, 0, 44, death_ctrl.size.x, title, 28, w_col, true)
		_center(death_ctrl, 0, 80, death_ctrl.size.x, MatchRules.end_reason, 15, TEXT, true)
		_center(death_ctrl, 0, 114, death_ctrl.size.x, "按 [F2] 打开设置返回大厅或重新开局", 14, MUTED, true)
		return
	if is_ob_mode or not is_instance_valid(controlled_robot):
		return
	var r := controlled_robot
	if not r.is_alive:
		death_ctrl.draw_style_box(_panel_style, Rect2(Vector2.ZERO, death_ctrl.size))
		death_ctrl.draw_line(Vector2(14, 2), Vector2(death_ctrl.size.x - 14, 2), RED, 3.0)
		_center(death_ctrl, 0, 42, death_ctrl.size.x, "车辆已阵亡", 24, RED, true)
		_center(death_ctrl, 0, 78, death_ctrl.size.x, "%.1f 秒后原地免费复活 (10%% HP 虚弱状态)" % maxf(0.0, r.respawn_timer), 16, TEXT, true)
		var bb_cost := MatchRules.get_buyback_cost(r)
		var gold := int(MatchRules.team_state.get(r.team, {}).get("gold", 0.0))
		var bb_col := MINT if gold >= bb_cost else HEAT
		_center(death_ctrl, 0, 114, death_ctrl.size.x, "[R] 立即买活满血无虚弱 (%d 金币 / 当前 %d)   |   [Tab] 切换队友" % [bb_cost, gold], 14, bb_col, true)
	elif r.weakened:
		var box := Rect2(0, 0, death_ctrl.size.x, 76)
		death_ctrl.draw_style_box(_panel_style, box)
		death_ctrl.draw_line(Vector2(14, 2), Vector2(death_ctrl.size.x - 14, 2), HEAT, 3.0)
		_center(death_ctrl, 0, 32, death_ctrl.size.x, "虚弱状态 (禁开火 / 禁占点 / 保护无敌 %.0fs)" % maxf(0.0, r.invuln_timer), 18, HEAT, true)
		_center(death_ctrl, 0, 58, death_ctrl.size.x, "请前往己方补给区 / 基地 / 友方前哨站解除虚弱", 14, TEXT, true)

func _draw_toast() -> void:
	if toast_timer <= 0.0 or toast_text == "":
		return
	toast_ctrl.draw_style_box(_panel_style, Rect2(Vector2.ZERO, toast_ctrl.size))
	var col := MINT if toast_ok else HEAT
	toast_ctrl.draw_line(Vector2(12, toast_ctrl.size.y - 2), Vector2(toast_ctrl.size.x - 12, toast_ctrl.size.y - 2), col, 2.0)
	_center(toast_ctrl, 0, 24, toast_ctrl.size.x, toast_text, 14, col, true)

func _draw_reticle() -> void:
	if is_ob_mode or not is_instance_valid(controlled_robot) or not controlled_robot.is_alive:
		return
	var c := reticle_ctrl.size * 0.5
	var col := Color(0.22, 1.0, 0.45, 0.92)
	if hit_flash_timer > 0.0:
		col = Color(1.0, 0.20, 0.15, 1.0)
	elif controlled_robot.auto_aim_active and (controlled_robot.ext_aim_valid or controlled_robot._player_builtin_aim_locked):
		col = Color(0.10, 0.92, 1.0, 0.98)
	elif controlled_robot.auto_aim_active:
		col = Color(1.0, 0.82, 0.20, 0.92)

	var gap := 7.0
	var length := 12.0
	reticle_ctrl.draw_circle(c, 2.0, col)
	reticle_ctrl.draw_line(c + Vector2(-gap - length, 0), c + Vector2(-gap, 0), col, 2.0)
	reticle_ctrl.draw_line(c + Vector2(gap, 0), c + Vector2(gap + length, 0), col, 2.0)
	reticle_ctrl.draw_line(c + Vector2(0, -gap - length), c + Vector2(0, -gap), col, 2.0)
	reticle_ctrl.draw_line(c + Vector2(0, gap), c + Vector2(0, gap + length), col, 2.0)

	# Hit-marker X ticks when armor hit confirmed
	if hit_flash_timer > 0.0:
		for d in [Vector2(-1, -1), Vector2(1, -1), Vector2(-1, 1), Vector2(1, 1)]:
			reticle_ctrl.draw_line(c + d * 6.0, c + d * 15.0, col, 2.5)

func _draw_minimap() -> void:
	var sx := MAP_SIZE.x / GameConfig.ARENA_WIDTH
	var sy := MAP_SIZE.y / GameConfig.ARENA_HEIGHT
	# Robots
	for r in MatchRules.get_all_robots():
		if not is_instance_valid(r) or not r.is_alive:
			continue
		var rm := GameConfig.godot_to_rm(r.global_position)
		var pt := Vector2(rm.x * sx, (GameConfig.ARENA_HEIGHT - rm.y) * sy)
		var col := RED if r.team == "red" else BLUE
		var rad := 5.0 if r == controlled_robot else 4.0
		minimap_ctrl.draw_circle(pt, rad, col)
		if r == controlled_robot:
			var look_dir := Vector2(-sin(r.gimbal_yaw), -cos(r.gimbal_yaw))
			minimap_ctrl.draw_line(pt, pt + look_dir * 12.0, Color(0.2, 1.0, 0.5), 2.0)
		if r.control_mode == "rl_ai" and (r.rl_has_spatial_target or r.rl_target_node_idx >= 0):
			var raw_tpos: Vector3 = r.rl_spatial_target_pos if r.rl_has_spatial_target else GameConfig.get_node_godot_pos_by_idx(r.rl_target_node_idx)
			var tpos := GameConfig.godot_to_rm(raw_tpos)
			var tpt := Vector2(tpos.x * sx, (GameConfig.ARENA_HEIGHT - tpos.y) * sy)
			minimap_ctrl.draw_line(pt, tpt, Color(1.0, 0.9, 0.2, 0.7), 1.5)
