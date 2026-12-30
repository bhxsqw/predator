extends CanvasLayer
## Esports Broadcast HUD: Crisp Windows CJK/Tabular Typography, 4-Territory Live Tug-of-War Strip,
## Sentry Tactical Stance Badges, Dynamic Auto-Aim Reticle & Full Post-Match Settlement Scoreboard.

const INK := Color("091420f0")
const INK_SOLID := Color("08121df8")
const LINE := Color("6e92ad52")
const TEXT := Color("f6f9fc")
const MUTED := Color("9bb3c7")
const MINT := Color("4ef2c8")
const CYAN := Color("38e4ff")
const RED := Color("ff5564")
const BLUE := Color("4ca6ff")
const HEAT := Color("ffb952")
const VULN := Color("d580ff")
const MAP_SIZE := Vector2(256, 138)
const MAP_COLORS := {
	"deck": Color("2d4654"), "highland": Color("41606d"), "step": Color("658490"),
	"wall": Color("8aa0ab"), "ramp": Color("547784"), "tunnel": Color("c4a162"),
	"fortress": Color("698795"), "road": Color("415865"), "vantage": Color("6b8494"),
}
const STANCE_LABELS := {
	"mobile": "机动",
	"attack": "进攻",
	"defense": "防御",
	"enh_mobile": "强机动",
	"enh_attack": "强进攻",
	"enh_defense": "强防御",
}
const TACTICAL_LABELS := {
	"auto": "自动",
	"balanced": "均衡",
	"blitz": "速攻",
	"fortress": "铁壁",
}
const HELP_ROWS := [
	["WASD", "全向移动", "鼠标/方向", "云台瞄准"],
	["左键", "开火射击", "按住右键", "自瞄锁定"],
	["Space", "轮腿跳跃", "Q", "小陀螺"],
	["B", "买弹(+100)", "R", "阵亡买活"],
	["G", "远程回血", "V", "切换视角"],
	["1–6", "哨兵姿态", "Tab", "单机换车"],
	["F3 / F4", "观战 / 节点", "F5", "再来一局"],
	["F6 / F7", "己/敌战术", "H", "帮助开关"],
	["Esc", "释放鼠标", "F2 / F11", "设置 / 全屏"],
]

var controlled_robot: Node = null
var is_ob_mode: bool = false
var hit_flash_timer: float = 0.0
var last_hit_damage: float = 0.0
var toast_text: String = ""
var toast_ok: bool = true
var toast_timer: float = 0.0

var score: Control
var perf_ctrl: Control
var tactic_ctrl: Control
var status: Control
var reticle_ctrl: Control
var death_ctrl: Control
var penalty_ctrl: Control
var toast_ctrl: Control
var help_panel: Control
var minimap_ctrl: Control
var map_background: Control

var regular := SystemFont.new()
var bold := SystemFont.new()
var num_bold := SystemFont.new()
var _panel_style := StyleBoxFlat.new()
var _solid_panel_style := StyleBoxFlat.new()
var _key_style := StyleBoxFlat.new()
var _previous_score: Array = []
var _previous_stats: Array = []
var _perf_accum: float = 0.0
var _perf_text: String = ""
var _tactic_sig: String = ""

func _ready() -> void:
	var cjk_names := PackedStringArray(["Microsoft YaHei UI", "Microsoft YaHei", "PingFang SC", "Noto Sans CJK SC"])
	regular.font_names = cjk_names
	regular.font_weight = 500
	regular.subpixel_positioning = TextServer.SUBPIXEL_POSITIONING_AUTO
	regular.hinting = TextServer.HINTING_LIGHT

	bold.font_names = cjk_names
	bold.font_weight = 700
	bold.subpixel_positioning = TextServer.SUBPIXEL_POSITIONING_AUTO
	bold.hinting = TextServer.HINTING_LIGHT

	num_bold.font_names = PackedStringArray(["Bahnschrift", "Segoe UI", "Consolas", "Arial"])
	num_bold.font_weight = 700
	num_bold.subpixel_positioning = TextServer.SUBPIXEL_POSITIONING_AUTO
	num_bold.hinting = TextServer.HINTING_LIGHT
	num_bold.fallbacks = [bold]

	_panel_style.bg_color = INK
	_panel_style.border_color = LINE
	_panel_style.set_border_width_all(1)
	_panel_style.set_corner_radius_all(8)
	_panel_style.shadow_color = Color(0, 0, 0, 0.30)
	_panel_style.shadow_size = 7

	_solid_panel_style.bg_color = INK_SOLID
	_solid_panel_style.border_color = Color("7ea6c478")
	_solid_panel_style.set_border_width_all(1)
	_solid_panel_style.set_corner_radius_all(10)
	_solid_panel_style.shadow_color = Color(0, 0, 0, 0.45)
	_solid_panel_style.shadow_size = 14

	_key_style.bg_color = Color("1f3244")
	_key_style.border_color = Color("5d809c55")
	_key_style.set_border_width_all(1)
	_key_style.set_corner_radius_all(4)

	score = _control("Score", Vector2(0.5, 0), Rect2(-416, 14, 832, 92), _draw_score)
	perf_ctrl = _control("Perf", Vector2(0, 0), Rect2(20, 14, 204, 32), _draw_perf)
	tactic_ctrl = _control("Tactics", Vector2(0, 0), Rect2(20, 52, 204, 36), _draw_tactics)
	status = _control("Status", Vector2(0, 1), Rect2(20, -220, 444, 200), _draw_status)
	help_panel = _control("Help", Vector2.ONE, Rect2(-374, -298, 354, 278), _draw_help)
	map_background = _control("Field", Vector2(1, 0), Rect2(-296, 14, 276, 158), _draw_field)
	minimap_ctrl = _control("Markers", Vector2(1, 0), Rect2(Vector2(-286, 24), MAP_SIZE), _draw_minimap)
	reticle_ctrl = _control("Reticle", Vector2.ZERO, Rect2(), _draw_reticle)
	reticle_ctrl.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	death_ctrl = _control("DeathBanner", Vector2(0.5, 0.5), Rect2(-295, -142, 590, 284), _draw_death_banner)
	toast_ctrl = _control("EconToast", Vector2(0.5, 0), Rect2(-250, 114, 500, 40), _draw_toast)
	penalty_ctrl = _control("Referee", Vector2.ZERO, Rect2(), _draw_penalty)
	penalty_ctrl.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	get_viewport().size_changed.connect(_layout)
	_layout()
	MatchRules.hit_event.connect(_on_hit_event)
	MatchRules.econ_notice.connect(_on_econ_notice)

func _on_hit_event(_target_id: String, attacker_id: String, dmg: float, _ttype: String) -> void:
	if is_instance_valid(controlled_robot) and attacker_id == controlled_robot.robot_id:
		hit_flash_timer = 0.20
		last_hit_damage = dmg

func _on_econ_notice(rid: String, msg: String, ok: bool) -> void:
	if rid == "" or (is_instance_valid(controlled_robot) and rid == controlled_robot.robot_id):
		toast_text = msg
		toast_ok = ok
		toast_timer = 3.4 if rid == "" else 2.6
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
	var viewport_size := get_viewport().get_visible_rect().size
	var map_top := 14.0 if viewport_size.x >= 1410.0 else 112.0
	map_background.offset_top = map_top
	map_background.offset_bottom = map_top + 158.0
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
	var values: Array = [remaining]
	for team in ["red", "blue"]:
		var state: Dictionary = MatchRules.team_state[team]
		values.append_array([
			int(state.base_hp),
			int(state.outpost_hp),
			int(round(float(state.control))),
			int(state.gold),
			int(state.get("tech_core_level", 0)),
			1 if bool(state.get("info_wave_fresh", false)) else 0,
			int(ceil(float(state.get("radar_dbl_active_s", 0.0)))),
			1 if (bool(state.get("base_armor_open", false)) or float(state.get("base_armor_temp_open_s", 0.0)) > 0.0) else 0,
			int(round(float(state.get("fortress_breach_progress", 0.0)) * 10.0)),
		])
	for tid in ["red_base", "red_outpost", "blue_outpost", "blue_base"]:
		var ter: Dictionary = MatchRules.territories.get(tid, {})
		values.append_array([
			str(ter.get("owner", "")),
			1 if bool(ter.get("contested", false)) else 0,
			int(round(float(ter.get("progress", 0.0)) * 10.0)),
			int(round(float(ter.get("rebuild_progress", 0.0)) * 10.0)),
		])
	for rk in ["red", "blue"]:
		var rrs: Dictionary = MatchRules.rune_state.get(rk, {})
		values.append_array([
			str(rrs.get("window_key", "")),
			int(round(float(rrs.get("progress_s", 0.0)) * 10.0)),
			int(ceil(float(rrs.get("buff_remaining_s", 0.0)))),
			str(rrs.get("buff_type", "")),
		])
	if values != _previous_score:
		_previous_score = values
		score.queue_redraw()

	var stats: Array = []
	if not is_ob_mode and is_instance_valid(controlled_robot):
		var r: Node = controlled_robot
		var on_fort: bool = MatchRules.is_at_own_active_fortress(r)
		var fort_res: int = int(MatchRules.get_fortress_reserve_remaining(r.team)) if on_fort else 0
		stats = [
			r.robot_id, r.archetype, r.first_person, r.is_alive, r.weakened,
			int(ceil(r.respawn_timer)), int(ceil(r.invuln_timer)), int(ceil(r.buyback_gun_lock_timer * 10.0)),
			int(r.hp), int(r.max_hp), int(r.heat), int(r.heat_limit), r.overheat_active,
			int(r.ammo), fort_res, int(r.level), int(r.xp),
			r.spin_top_enabled, r.tunnel_fold_state, int(round(r.tunnel_cooling_timer)),
			r.active_crossing_types.size(), r.crossing_def_timer > 0.0,
			r.auto_aim_active, r.ext_aim_valid or r._player_builtin_aim_locked,
			MatchRules.is_team_double_vulnerable(r.team),
		]
		if r.archetype == "tunnel_sentry":
			stats.append_array([
				r.stance, int(round(r.stance_cd * 10.0)), r.is_stance_decayed(),
				int(r.sentry_free_ammo_bank),
				int(round(r.enh_budgets.enh_mobile)),
				int(round(r.enh_budgets.enh_attack)),
				int(round(r.enh_budgets.enh_defense)),
			])
	if stats != _previous_stats:
		_previous_stats = stats
		status.queue_redraw()
	death_ctrl.queue_redraw()
	penalty_ctrl.queue_redraw()
	reticle_ctrl.queue_redraw()
	minimap_ctrl.queue_redraw()

	_perf_accum += delta
	if _perf_accum >= 0.25:
		_perf_accum = 0.0
		var fps := int(round(Engine.get_frames_per_second()))
		var phys_hz := Engine.physics_ticks_per_second
		var rl_tag := "RL·ON" if AppSettings.enable_rl_bridge else "AI·LOCAL"
		var next_perf := "%d FPS · %dHz · %s" % [fps, phys_hz, rl_tag]
		if next_perf != _perf_text:
			_perf_text = next_perf
			perf_ctrl.queue_redraw()
		var rlb := get_parent().get_node_or_null("RLBridge")
		if is_instance_valid(rlb):
			var sig := "%s|%s|%s|%s" % [
				str(rlb.team_tactical_mode.get("red", "auto")),
				str(rlb.team_active_style.get("red", "balanced")),
				str(rlb.team_tactical_mode.get("blue", "auto")),
				str(rlb.team_active_style.get("blue", "balanced")),
			]
			if sig != _tactic_sig:
				_tactic_sig = sig
				tactic_ctrl.queue_redraw()

func _text(ctrl: Control, x: float, y: float, value: String, px: int, color: Color = TEXT,
		strong: bool = false, width: float = -1, align: HorizontalAlignment = HORIZONTAL_ALIGNMENT_LEFT,
		numeric: bool = false) -> void:
	var f: Font = num_bold if numeric else (bold if strong else regular)
	ctrl.draw_string(f, Vector2(x, y), value, align, width, px, color)

func _center(ctrl: Control, x: float, y: float, width: float, value: String, px: int, color: Color,
		strong := false, numeric := false) -> void:
	_text(ctrl, x, y, value, px, color, strong, width, HORIZONTAL_ALIGNMENT_CENTER, numeric)

func _draw_pill(ctrl: Control, rect: Rect2, bg: Color, border: Color = Color.TRANSPARENT, radius: int = 5) -> void:
	var sb := StyleBoxFlat.new()
	sb.bg_color = bg
	sb.border_color = border
	sb.set_border_width_all(1 if border.a > 0.01 else 0)
	sb.set_corner_radius_all(radius)
	ctrl.draw_style_box(sb, rect)

func _draw_perf() -> void:
	if _perf_text == "":
		return
	perf_ctrl.draw_style_box(_panel_style, Rect2(Vector2.ZERO, perf_ctrl.size))
	_center(perf_ctrl, 0, 22, perf_ctrl.size.x, _perf_text, 13, MINT, true, true)

func _draw_tactics() -> void:
	var rlb := get_parent().get_node_or_null("RLBridge")
	if not is_instance_valid(rlb):
		return
	tactic_ctrl.draw_style_box(_panel_style, Rect2(Vector2.ZERO, tactic_ctrl.size))
	var rm: String = str(rlb.team_tactical_mode.get("red", "auto"))
	var rs: String = str(rlb.team_active_style.get("red", "balanced"))
	var bm: String = str(rlb.team_tactical_mode.get("blue", "auto"))
	var bs: String = str(rlb.team_active_style.get("blue", "balanced"))
	var r_lbl: String = str(TACTICAL_LABELS.get(rs, rs)) + ("*" if rm == "auto" else "")
	var b_lbl: String = str(TACTICAL_LABELS.get(bs, bs)) + ("*" if bm == "auto" else "")
	_draw_pill(tactic_ctrl, Rect2(6, 5, 92, 26), Color(RED, 0.16), Color(RED, 0.50), 5)
	_center(tactic_ctrl, 6, 23, 92, "红:" + r_lbl, 13, RED, true)
	_draw_pill(tactic_ctrl, Rect2(106, 5, 92, 26), Color(BLUE, 0.16), Color(BLUE, 0.50), 5)
	_center(tactic_ctrl, 106, 23, 92, "蓝:" + b_lbl, 13, BLUE, true)

func _draw_score() -> void:
	if _previous_score.is_empty():
		return
	var w := 832.0
	score.draw_style_box(_panel_style, Rect2(0, 0, w, 90))
	score.draw_line(Vector2(10, 58), Vector2(w - 10, 58), Color(1, 1, 1, 0.08), 1.0)

	var r_ctrl := int(_previous_score[3])
	var b_ctrl := int(_previous_score[12])

	for side in range(2):
		var accent := RED if side == 0 else BLUE
		var offset := 1 + side * 9
		var anchor := 0.0 if side == 0 else w
		var dir := 1.0 if side == 0 else -1.0
		var badge_x := 6.0 if side == 0 else (w - 76.0)
		_draw_pill(score, Rect2(badge_x, 6, 70, 46), Color(accent, 0.16), Color(accent, 0.45), 6)
		_center(score, badge_x, 26, 70, "红方 RED" if side == 0 else "蓝方 BLUE", 13, accent, true)
		var tc_lv := int(_previous_score[offset + 4])
		var iw_on := int(_previous_score[offset + 5]) > 0
		var tc_tag := "核Lv.%d%s" % [tc_lv, " · 波" if iw_on else ""]
		_center(score, badge_x, 44, 70, tc_tag, 12, MINT if iw_on else MUTED, true)
		score.draw_line(Vector2(anchor + 8.0 * dir, 1.5), Vector2(anchor + 348.0 * dir, 1.5), accent, 2.5)

		var labels := ["基地血量", "前哨血量", "占点积分", "可用金币"]
		for i in range(4):
			var col_cx := anchor + dir * (114.0 + 66.0 * float(i))
			var box_x := col_cx - 33.0
			_center(score, box_x, 22, 66, labels[i], 13, MUTED)
			var val := int(_previous_score[offset + i])
			var v_col := TEXT
			if i == 1 and val <= 0:
				v_col = Color("6f8294")
			elif i == 2 and ((side == 0 and r_ctrl > b_ctrl) or (side == 1 and b_ctrl > r_ctrl)):
				v_col = MINT
			elif i == 0 and int(_previous_score[offset + 7]) > 0:
				v_col = HEAT
			_center(score, box_x, 47, 66, str(val), 20, v_col, true, true)

	# Center countdown clock trapezoid
	score.draw_colored_polygon(PackedVector2Array([
		Vector2(348, 0), Vector2(484, 0), Vector2(472, 58), Vector2(360, 58)
	]), Color("132836"))
	var remaining: int = _previous_score[0]
	var clk_col := RED if remaining <= 15 else (HEAT if remaining <= 60 else MINT)
	score.draw_line(Vector2(360, 57), Vector2(472, 57), clk_col, 2.5)
	_center(score, 348, 42, 136, "%02d:%02d" % [int(remaining / 60.0), remaining % 60], 33, clk_col, true, true)

	# Bottom Row (y=59..89): 4 Official Territory Pills + Center Tactical Alert / Breach Status
	var pill_defs := [
		{"tid": "red_base", "label": "红基地 +3", "x": 10.0, "w": 116.0},
		{"tid": "red_outpost", "label": "红前哨 +1", "x": 134.0, "w": 116.0},
		{"tid": "blue_outpost", "label": "蓝前哨 +1", "x": 582.0, "w": 116.0},
		{"tid": "blue_base", "label": "蓝基地 +3", "x": 706.0, "w": 116.0},
	]
	for pd in pill_defs:
		var ter: Dictionary = MatchRules.territories.get(pd["tid"], {})
		var owner: String = str(ter.get("owner", "red"))
		var contested: bool = bool(ter.get("contested", false))
		var prog: float = clampf(float(ter.get("progress", 0.0)) / 5.0, 0.0, 1.0)
		var reb_prog: float = clampf(float(ter.get("rebuild_progress", 0.0)) / 5.0, 0.0, 1.0)
		var o_col := RED if owner == "red" else BLUE
		var border_col := HEAT if contested else Color(o_col, 0.58)
		var rect := Rect2(float(pd["x"]), 63.0, float(pd["w"]), 21.0)
		_draw_pill(score, rect, Color(o_col, 0.16), border_col, 4)
		if prog > 0.01:
			var cap_col := BLUE if owner == "red" else RED
			score.draw_rect(Rect2(rect.position.x + 2, rect.end.y - 4, (rect.size.x - 4) * prog, 2.5), cap_col)
		elif reb_prog > 0.01:
			score.draw_rect(Rect2(rect.position.x + 2, rect.end.y - 4, (rect.size.x - 4) * reb_prog, 2.5), MINT)
		var txt := str(pd["label"]) + (" [争]" if contested else "")
		_center(score, rect.position.x, 79.0, rect.size.x, txt, 12, HEAT if contested else TEXT, true)

	# Center tactical alert (x=258..574)
	var alert_txt := "控制区态势  ·  同取双前哨 +1/s  ·  同取双基地 +3/s"
	var alert_col := MUTED
	var r_dbl := float(MatchRules.team_state["red"].get("radar_dbl_active_s", 0.0))
	var b_dbl := float(MatchRules.team_state["blue"].get("radar_dbl_active_s", 0.0))
	var r_breach := float(MatchRules.team_state["red"].get("fortress_breach_progress", 0.0))
	var b_breach := float(MatchRules.team_state["blue"].get("fortress_breach_progress", 0.0))
	var r_open := bool(MatchRules.team_state["red"].get("base_armor_open", false)) or float(MatchRules.team_state["red"].get("base_armor_temp_open_s", 0.0)) > 0.0
	var b_open := bool(MatchRules.team_state["blue"].get("base_armor_open", false)) or float(MatchRules.team_state["blue"].get("base_armor_temp_open_s", 0.0)) > 0.0
	if r_breach > 0.1 or b_breach > 0.1:
		var bt_lbl := "蓝破红堡垒" if r_breach >= b_breach else "红破蓝堡垒"
		var bv := maxf(r_breach, b_breach)
		alert_txt = "%s %.1f / 10.0s (基地展开倒计时)" % [bt_lbl, bv]
		alert_col = HEAT
	elif r_dbl > 0.1 or b_dbl > 0.1:
		var dt_lbl := "蓝方双倍易伤" if r_dbl >= b_dbl else "红方双倍易伤"
		alert_txt = "雷达标记生效: %s %.0fs" % [dt_lbl, maxf(r_dbl, b_dbl)]
		alert_col = VULN
	elif r_open or b_open:
		var op_lbl := "红/蓝基地护甲展开!" if (r_open and b_open) else ("红方基地护甲展开!" if r_open else "蓝方基地护甲展开!")
		alert_txt = op_lbl + " 地面直击开启"
		alert_col = HEAT
	else:
		var r_rs: Dictionary = MatchRules.rune_state.get("red", {})
		var b_rs: Dictionary = MatchRules.rune_state.get("blue", {})
		var r_rb: float = float(r_rs.get("buff_remaining_s", 0.0))
		var b_rb: float = float(b_rs.get("buff_remaining_s", 0.0))
		var r_rp: float = float(r_rs.get("progress_s", 0.0))
		var b_rp: float = float(b_rs.get("progress_s", 0.0))
		if r_rp > 0.05 or b_rp > 0.05:
			var side_r := "红方" if r_rp >= b_rp else "蓝方"
			var rs_act: Dictionary = r_rs if r_rp >= b_rp else b_rs
			var r_nm := "大符" if str(rs_act.get("window_type", "")) == "large" else "小符"
			var pct := int(round(100.0 * clampf(float(rs_act.get("progress_s", 0.0)) / maxf(1.0, float(rs_act.get("req_s", 5.0))), 0.0, 1.0)))
			alert_txt = "%s步兵正在激活%s (%d%%)" % [side_r, r_nm, pct]
			alert_col = CYAN
		elif r_rb > 0.1 or b_rb > 0.1:
			var side_b := "红方" if r_rb >= b_rb else "蓝方"
			var rs_b: Dictionary = r_rs if r_rb >= b_rb else b_rs
			var b_nm := "大符 2×攻/冷" if str(rs_b.get("buff_type", "")) == "large" else "小符 +25%防"
			alert_txt = "%s%s生效中 (%.0fs)" % [side_b, b_nm, maxf(r_rb, b_rb)]
			alert_col = MINT
		elif MatchRules.is_rune_window_open("red") or MatchRules.is_rune_window_open("blue"):
			var wt := str(r_rs.get("window_type", b_rs.get("window_type", "small")))
			alert_txt = "能量机关[%s]窗口开启 · 步兵可前往高地打符位激活" % ("大符" if wt == "large" else "小符")
			alert_col = CYAN
	_center(score, 256.0, 79.0, 320.0, alert_txt, 13, alert_col, alert_col != MUTED)

func _draw_status() -> void:
	if is_ob_mode or not is_instance_valid(controlled_robot):
		status.draw_style_box(_panel_style, Rect2(0, 114, 392, 86))
		_text(status, 18, 146, "自由观战视角", 20, TEXT, true)
		_draw_pill(status, Rect2(148, 128, 46, 22), Color(MINT, 0.16), Color(MINT, 0.5), 4)
		_center(status, 148, 144, 46, "OB", 13, MINT, true)
		var hint := "F2 打开设置" if NetworkManager.is_lan_active and not is_instance_valid(controlled_robot) else "F3 返回控车"
		_text(status, 18, 178, "WASD + E/C 升降漫游   ·   鼠标转向   ·   %s" % hint, 14, MUTED)
		return

	var r: Node = controlled_robot
	var sentry: bool = r.archetype == "tunnel_sentry"
	var y := 0.0 if sentry else 28.0
	var card_w := 444.0
	status.draw_style_box(_panel_style, Rect2(0, y, card_w, 200.0 - y))
	var team_col := RED if r.team == "red" else BLUE
	status.draw_line(Vector2(10, y + 1.5), Vector2(card_w - 10, y + 1.5), team_col, 2.5)

	var label := str(GameConfig.ARCHETYPES[r.archetype].label).get_slice(" ", 0)
	if not sentry:
		label += "  Lv.%d" % int(r.level)
	_text(status, 18, y + 31, label, 20, TEXT, true)

	# Dynamic non-overlapping callsign placement right after title!
	var title_px := bold.get_string_size(label, HORIZONTAL_ALIGNMENT_LEFT, -1, 20).x
	var unit_id := str(r.robot_id).trim_suffix("_" + str(r.archetype))
	var id_x := 18.0 + title_px + 12.0
	_draw_pill(status, Rect2(id_x, y + 13, 98, 22), Color(team_col, 0.14), Color(team_col, 0.40), 4)
	_center(status, id_x, y + 29, 98, unit_id, 13, team_col, true)

	var view_tag := "FPV 第一人称" if r.first_person else "TPV 第三人称"
	_text(status, card_w - 132, y + 30, view_tag, 14, MINT, true, 114, HORIZONTAL_ALIGNMENT_RIGHT)
	status.draw_line(Vector2(18, y + 44), Vector2(card_w - 18, y + 44), LINE)

	# HP & Heat Bars
	var hp_col := RED if (r.hp / maxf(1.0, r.max_hp)) < 0.30 else MINT
	_bar(y + 68, "生命", r.hp, r.max_hp, hp_col)
	var cool_s: float = r.get_effective_cooling_rate() if r.has_method("get_effective_cooling_rate") else float(r.cooling_rate)
	var cool_tag := "0热无限" if (sentry and r.stance == "enh_attack") else ("-%d/s" % int(round(cool_s)))
	_bar(y + 96, "超热!" if r.overheat_active else "热量", r.heat, r.heat_limit, RED if r.overheat_active else HEAT, cool_tag)

	# Right-side Ammo Box
	var ammo_box := Rect2(336, y + 51, 90, 54)
	_draw_pill(status, ammo_box, Color("112232"), LINE, 6)
	var on_fort: bool = MatchRules.is_at_own_active_fortress(r)
	var fort_res: int = int(MatchRules.get_fortress_reserve_remaining(r.team)) if on_fort else 0
	var ammo_cap_txt := ("备弹+%d" % fort_res) if fort_res > 0 else "允许发弹"
	_center(status, ammo_box.position.x, y + 68, ammo_box.size.x, ammo_cap_txt, 12, MINT if fort_res > 0 else MUTED, fort_res > 0)
	var ammo_col := RED if int(r.ammo) <= 0 else (HEAT if int(r.ammo) < 30 else TEXT)
	_center(status, ammo_box.position.x, y + 97, ammo_box.size.x, str(r.ammo), 25, ammo_col, true, true)

	# Row 1 of tactical badges: Chassis/Spin + Tunnel/Crossing buffs
	var bonus := "跨越+50%" if r.active_crossing_types.size() >= 2 else ("跨越+25%" if r.crossing_def_timer > 0.0 else "无增益")
	var spin_txt := "倒云台过洞" if r.tunnel_fold_state != "normal" else ("小陀螺·开" if r.spin_top_enabled else "常规行驶")
	var spin_col := HEAT if r.tunnel_fold_state != "normal" else (MINT if r.spin_top_enabled else MUTED)
	_text(status, 18, y + 125, "底盘: %s" % spin_txt, 14, spin_col, r.spin_top_enabled or r.tunnel_fold_state != "normal")
	var cool_buff_txt := ("隧道冷却 %.0fs" % r.tunnel_cooling_timer) if r.tunnel_cooling_timer > 0.5 else "隧道冷却 0s"
	_text(status, 156, y + 125, "%s   ·   %s" % [cool_buff_txt, bonus], 14, MINT if (r.tunnel_cooling_timer > 0.5 or r.crossing_def_timer > 0.0) else MUTED)

	# Row 2: Auto-Aim + Invuln / Double-Vuln / Quick Economy keys
	var aim_locked: bool = r.auto_aim_active and (r.ext_aim_valid or r._player_builtin_aim_locked)
	var aim_txt := "右键自瞄: 已锁定" if aim_locked else ("右键自瞄: 搜敌中" if r.auto_aim_active else "右键自瞄: 待机")
	var aim_col := CYAN if aim_locked else (HEAT if r.auto_aim_active else MUTED)
	_text(status, 18, y + 149, aim_txt, 14, aim_col, r.auto_aim_active)

	var extra_tag := "[B]买弹  [G]远程回血"
	var extra_col := MUTED
	if r.buyback_gun_lock_timer > 0.1:
		extra_tag = "买活无敌禁火 %.1fs" % r.buyback_gun_lock_timer
		extra_col = HEAT
	elif r.invuln_timer > 0.1:
		extra_tag = "复活无敌保护 %.0fs" % r.invuln_timer
		extra_col = MINT
	elif MatchRules.is_team_double_vulnerable(r.team):
		extra_tag = "警告: 承受双倍易伤!"
		extra_col = VULN
	_text(status, 176, y + 149, extra_tag, 14, extra_col, extra_col != MUTED)

	# Row 3 (Sentry Only): Clean Chinese Stance Badge + Cooldown + Free Ammo Bank + 15s Enhanced Budgets
	if sentry:
		status.draw_line(Vector2(18, 159), Vector2(card_w - 18, 159), Color(1, 1, 1, 0.07))
		var st_cn: String = STANCE_LABELS.get(r.stance, r.stance)
		var is_enh := str(r.stance).begins_with("enh_")
		var dec_tag := "·衰减" if r.is_stance_decayed() else ""
		var st_col := CYAN if is_enh else (HEAT if dec_tag != "" else MINT)
		_draw_pill(status, Rect2(18, 166, 82, 22), Color(st_col, 0.16), Color(st_col, 0.55), 4)
		_center(status, 18, 182, 82, st_cn + dec_tag, 13, st_col, true)
		var cd_txt := ("CD %.1fs" % r.stance_cd) if r.stance_cd > 0.05 else "就绪"
		var sentry_info := "%s  |  补给弹库 %d  |  强化 机%.0f 攻%.0f 防%.0f" % [
			cd_txt, int(r.sentry_free_ammo_bank),
			r.enh_budgets.enh_mobile, r.enh_budgets.enh_attack, r.enh_budgets.enh_defense
		]
		_text(status, 108, 182, sentry_info, 13, TEXT if is_enh else MUTED, false)

func _bar(y: float, caption: String, value: float, maximum: float, color: Color, suffix: String = "") -> void:
	_text(status, 18, y, caption, 14, MUTED, true)
	var track := Rect2(60, y - 10, 140, 9)
	_draw_pill(status, track, Color("223545"), Color.TRANSPARENT, 4)
	var fill_ratio := clampf(value / maxf(maximum, 0.001), 0.0, 1.0)
	if fill_ratio > 0.005:
		_draw_pill(status, Rect2(60, y - 10, maxf(6.0, 140.0 * fill_ratio), 9), color, Color.TRANSPARENT, 4)
	var txt := "%d/%d" % [int(value), int(maximum)]
	if suffix != "":
		txt += " (%s)" % suffix
	_text(status, 208, y, txt, 14, TEXT, true, -1, HORIZONTAL_ALIGNMENT_LEFT, true)

func _draw_help() -> void:
	help_panel.draw_style_box(_panel_style, Rect2(Vector2.ZERO, help_panel.size))
	_text(help_panel, 16, 28, "战术操作指南", 16, TEXT, true)
	_text(help_panel, 280, 28, "[H] 隐藏", 13, MINT, true)
	help_panel.draw_line(Vector2(16, 39), Vector2(338, 39), LINE)
	for i in range(HELP_ROWS.size()):
		var row: Array = HELP_ROWS[i]
		var y := 48 + i * 25
		for col in range(2):
			var x := 16 if col == 0 else 176
			var width := 58 if col == 0 else 76
			help_panel.draw_style_box(_key_style, Rect2(x, y, width, 20))
			_center(help_panel, x, y + 15, width, row[col * 2], 12, MINT if (row[col * 2] == "F5" or row[col * 2] == "F6 / F7") else TEXT, true)
			_text(help_panel, x + width + 8, y + 15, row[col * 2 + 1], 13, MUTED)

func _draw_field() -> void:
	map_background.draw_style_box(_panel_style, Rect2(Vector2.ZERO, map_background.size))
	var origin := Vector2(10, 10)
	map_background.draw_rect(Rect2(origin, MAP_SIZE), Color("142430"))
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
		map_background.draw_line(pos, pos + Vector2(0, MAP_SIZE.y), RED if edge == 0 else BLUE, 2.5)

func _draw_penalty() -> void:
	if is_ob_mode or not is_instance_valid(controlled_robot) or MatchRules.match_finished:
		return
	var penalty = controlled_robot.penalty
	var size := penalty_ctrl.size
	var middle := size.y * 0.5
	if penalty.ejected or penalty.screen_s > 0.0:
		# Draw above the reticle, video and minimap, including on a LAN client.
		penalty_ctrl.draw_rect(Rect2(Vector2.ZERO, size), Color("080f18"))
		var title := "红牌罚下" if penalty.ejected else "黄牌判罚  ·  图传暂停"
		var detail := "本局无法复活" if penalty.ejected else "%.1f 秒后恢复图传" % penalty.screen_s
		if not penalty.ejected and penalty.next_card_s >= 0.0:
			detail = "累计黄牌 %d/3    %.1f 秒后再次判罚" % [penalty.yellow_cards, penalty.next_card_s]
		if penalty.ejected and not NetworkManager.is_lan_active:
			detail += "    [Tab] 切换队友"
		_center(penalty_ctrl, 0, middle - 15, size.x, title, 26, RED if penalty.ejected else HEAT, true)
		_center(penalty_ctrl, 0, middle + 24, size.x, detail, 17, TEXT)
		if penalty.next_card_s >= 0.0:
			_center(penalty_ctrl, 0, middle + 60, size.x, "请立即驶离对方装配区", 16, HEAT)
		return
	if penalty.chassis_s <= 0.0 and penalty.next_card_s < 0.0:
		return
	var message := "对方装配区，请驶离    %.1f 秒后黄牌" % penalty.next_card_s
	if penalty.chassis_s > 0.0:
		message = "黄牌判罚    哨兵底盘断电 %.1f 秒" % penalty.chassis_s
	var box := Rect2((size.x - 360) * 0.5, 162, 360, 40)
	penalty_ctrl.draw_style_box(_solid_panel_style, box)
	_center(penalty_ctrl, box.position.x, box.position.y + 26, box.size.x, message, 17, HEAT, true)

func _draw_death_banner() -> void:
	if MatchRules.match_finished:
		var box := Rect2(Vector2.ZERO, death_ctrl.size)
		death_ctrl.draw_style_box(_solid_panel_style, box)
		var w_team: String = MatchRules.winner_team
		var w_col := RED if w_team == "red" else (BLUE if w_team == "blue" else MINT)
		var title := "红方胜利  VICTORY" if w_team == "red" else ("蓝方胜利  VICTORY" if w_team == "blue" else "比赛平局  DRAW")
		death_ctrl.draw_line(Vector2(16, 2), Vector2(box.size.x - 16, 2), w_col, 3.5)
		_center(death_ctrl, 0, 42, box.size.x, title, 30, w_col, true)
		_center(death_ctrl, 0, 72, box.size.x, MatchRules.end_reason, 15, TEXT, true)
		death_ctrl.draw_line(Vector2(28, 86), Vector2(box.size.x - 28, 86), LINE)

		# Post-Match Red vs Blue Comparison Table
		var rs: Dictionary = MatchRules.team_state["red"]
		var bs: Dictionary = MatchRules.team_state["blue"]
		_center(death_ctrl, 54, 110, 150, "红方 RED", 15, RED, true)
		_center(death_ctrl, 220, 110, 150, "赛事技术统计", 14, MUTED, true)
		_center(death_ctrl, 386, 110, 150, "蓝方 BLUE", 15, BLUE, true)

		var rows := [
			["控制区占点积分", "%d" % int(round(float(rs.get("control", 0.0)))), "%d" % int(round(float(bs.get("control", 0.0))))],
			["基地剩余血量", "%d" % int(round(float(rs.get("base_hp", 0.0)))), "%d" % int(round(float(bs.get("base_hp", 0.0))))],
			["前哨站剩余血量", "%d" % int(round(float(rs.get("outpost_hp", 0.0)))), "%d" % int(round(float(bs.get("outpost_hp", 0.0))))],
			["全队累计总伤害", "%d" % int(round(float(rs.get("total_damage", 0.0)))), "%d" % int(round(float(bs.get("total_damage", 0.0))))],
			["击败敌方次数", "%d" % int(rs.get("kills", 0)), "%d" % int(bs.get("kills", 0))],
		]
		for ri in range(rows.size()):
			var ry := 136.0 + float(ri) * 23.0
			var r_val := int(rows[ri][1])
			var b_val := int(rows[ri][2])
			_center(death_ctrl, 54, ry, 150, rows[ri][1], 16, MINT if r_val > b_val else TEXT, true, true)
			_center(death_ctrl, 220, ry, 150, rows[ri][0], 14, MUTED)
			_center(death_ctrl, 386, ry, 150, rows[ri][2], 16, MINT if b_val > r_val else TEXT, true, true)

		death_ctrl.draw_line(Vector2(28, 244), Vector2(box.size.x - 28, 244), LINE)
		var rematch_hint := "按 [F5] 立即再来一局     |     按 [F2] 打开设置 / 返回大厅" if not NetworkManager.is_lan_active else "按 [F2] 打开设置 / 返回大厅"
		_center(death_ctrl, 0, 268, box.size.x, rematch_hint, 14, MINT, true)
		return

	if is_ob_mode or not is_instance_valid(controlled_robot):
		return
	var r: Node = controlled_robot
	if r.penalty.ejected:
		return
	if not r.is_alive:
		var dbox := Rect2(35, 62, 520, 154)
		death_ctrl.draw_style_box(_solid_panel_style, dbox)
		death_ctrl.draw_line(Vector2(dbox.position.x + 14, dbox.position.y + 2), Vector2(dbox.end.x - 14, dbox.position.y + 2), RED, 3.0)
		_center(death_ctrl, dbox.position.x, dbox.position.y + 42, dbox.size.x, "车辆已阵亡", 26, RED, true)
		_center(death_ctrl, dbox.position.x, dbox.position.y + 80, dbox.size.x, "%.1f 秒后原地免费复活 (10%% HP 虚弱状态)" % maxf(0.0, r.respawn_timer), 16, TEXT, true)
		var bb_cost := MatchRules.get_buyback_cost(r)
		var gold := int(MatchRules.team_state.get(r.team, {}).get("gold", 0.0))
		var bb_col := MINT if gold >= bb_cost else HEAT
		_center(death_ctrl, dbox.position.x, dbox.position.y + 118, dbox.size.x, "[R] 立即买活满血无虚弱 (%d 金币 / 当前 %d)   ·   [Tab] 切换队友" % [bb_cost, gold], 14, bb_col, true)
	elif r.weakened:
		var wbox := Rect2(45, 92, 500, 84)
		death_ctrl.draw_style_box(_solid_panel_style, wbox)
		death_ctrl.draw_line(Vector2(wbox.position.x + 14, wbox.position.y + 2), Vector2(wbox.end.x - 14, wbox.position.y + 2), HEAT, 3.0)
		_center(death_ctrl, wbox.position.x, wbox.position.y + 35, wbox.size.x, "虚弱状态 (禁开火 / 禁占点 / 保护无敌 %.0fs)" % maxf(0.0, r.invuln_timer), 18, HEAT, true)
		_center(death_ctrl, wbox.position.x, wbox.position.y + 63, wbox.size.x, "请前往己方补给区 / 基地 / 友方前哨站解除虚弱", 14, TEXT, true)
	elif r.archetype != "tunnel_sentry" and MatchRules.is_rune_window_open(r.team) and MatchRules.is_robot_on_rune_pad(r):
		var rs: Dictionary = MatchRules.rune_state.get(r.team, {})
		var lit_c: int = int(rs.get("lit_count", 0))
		var rtype_cn := "大能量机关" if str(rs.get("window_type", "")) == "large" else "小能量机关"
		var rbox := Rect2(35, 198, 520, 68)
		death_ctrl.draw_style_box(_solid_panel_style, rbox)
		var rcol := HEAT if r._player_rune_aim_active else CYAN
		death_ctrl.draw_line(Vector2(rbox.position.x + 14, rbox.position.y + 2), Vector2(rbox.end.x - 14, rbox.position.y + 2), rcol, 3.0)
		var status_str := "打符自瞄已锁定! [左键击打亮起扇叶]" if r._player_rune_aim_active else "按住 [右键] 开启打符自瞄  ·  [左键] 击打亮起扇叶"
		_center(death_ctrl, rbox.position.x, rbox.position.y + 27, rbox.size.x, "%s激活区  [%d / 5]" % [rtype_cn, lit_c], 17, rcol, true)
		_center(death_ctrl, rbox.position.x, rbox.position.y + 52, rbox.size.x, status_str, 13, TEXT, true)

func _draw_toast() -> void:
	if toast_timer <= 0.0 or toast_text == "":
		return
	toast_ctrl.draw_style_box(_solid_panel_style, Rect2(Vector2.ZERO, toast_ctrl.size))
	var col := MINT if toast_ok else HEAT
	toast_ctrl.draw_line(Vector2(14, toast_ctrl.size.y - 2), Vector2(toast_ctrl.size.x - 14, toast_ctrl.size.y - 2), col, 2.5)
	_center(toast_ctrl, 0, 26, toast_ctrl.size.x, toast_text, 15, col, true)

func _draw_reticle() -> void:
	if is_ob_mode or not is_instance_valid(controlled_robot) or not controlled_robot.is_alive:
		return
	var r: Node = controlled_robot
	var c := reticle_ctrl.size * 0.5
	var locked: bool = r.auto_aim_active and (r.ext_aim_valid or r._player_builtin_aim_locked)
	var col := Color(0.26, 1.0, 0.56, 0.95)
	if hit_flash_timer > 0.0:
		col = Color(1.0, 0.25, 0.22, 1.0)
	elif locked:
		col = Color(0.18, 0.94, 1.0, 0.98)
	elif r.auto_aim_active:
		col = Color(1.0, 0.80, 0.24, 0.95)

	var shadow := Color(0.0, 0.0, 0.0, 0.65)
	var gap := 6.0 if locked else 8.0
	var length := 13.0
	reticle_ctrl.draw_circle(c, 3.2, shadow)
	reticle_ctrl.draw_circle(c, 2.1, col)
	for d in [Vector2(-1, 0), Vector2(1, 0), Vector2(0, -1), Vector2(0, 1)]:
		reticle_ctrl.draw_line(c + d * gap, c + d * (gap + length), shadow, 4.0)
		reticle_ctrl.draw_line(c + d * gap, c + d * (gap + length), col, 2.0)

	# Tactical corner lock brackets when RMB auto-aim locks onto armor plate
	if locked:
		var b := 17.0
		var arm := 6.0
		for sx in [-1.0, 1.0]:
			for sy in [-1.0, 1.0]:
				var corner := c + Vector2(sx * b, sy * b)
				reticle_ctrl.draw_line(corner, corner + Vector2(-sx * arm, 0), col, 2.0)
				reticle_ctrl.draw_line(corner, corner + Vector2(0, -sy * arm), col, 2.0)

	# Subtle peripheral heat arc around reticle when heat >= 30%
	var heat_ratio := clampf(float(r.heat) / maxf(1.0, float(r.heat_limit)), 0.0, 1.0)
	if heat_ratio >= 0.30:
		var arc_col := RED if r.overheat_active else (HEAT if heat_ratio >= 0.75 else Color(MINT, 0.65))
		reticle_ctrl.draw_arc(c, 26.0, deg_to_rad(135.0), deg_to_rad(135.0 + 270.0 * heat_ratio), 24, arc_col, 2.4)

	# Hit-marker X ticks + floating damage pop when armor hit confirmed
	if hit_flash_timer > 0.0:
		for d in [Vector2(-1, -1), Vector2(1, -1), Vector2(-1, 1), Vector2(1, 1)]:
			reticle_ctrl.draw_line(c + d * 6.5, c + d * 16.5, shadow, 4.2)
			reticle_ctrl.draw_line(c + d * 6.5, c + d * 16.5, col, 2.5)
		if last_hit_damage > 0.0:
			_text(reticle_ctrl, c.x + 20.0, c.y - 12.0, "-%d" % int(round(last_hit_damage)), 15, col, true, -1, HORIZONTAL_ALIGNMENT_LEFT, true)

func _draw_minimap() -> void:
	var sx := MAP_SIZE.x / GameConfig.ARENA_WIDTH
	var sy := MAP_SIZE.y / GameConfig.ARENA_HEIGHT

	# Territory node ownership rings on minimap
	var ter_nodes := [
		["R_OUTPOST", "red_outpost"], ["B_OUTPOST", "blue_outpost"],
		["R_BASE", "red_base"], ["B_BASE", "blue_base"],
	]
	for pair in ter_nodes:
		var rm_n := GameConfig.godot_to_rm(GameConfig.get_node_godot_pos(pair[0]))
		var npt := Vector2(rm_n.x * sx, (GameConfig.ARENA_HEIGHT - rm_n.y) * sy)
		var ter: Dictionary = MatchRules.territories.get(pair[1], {})
		var t_col := HEAT if bool(ter.get("contested", false)) else (RED if str(ter.get("owner", "red")) == "red" else BLUE)
		minimap_ctrl.draw_arc(npt, 7.5, 0.0, TAU, 18, Color(t_col, 0.72), 1.6)

	# Robots
	for r in MatchRules.get_all_robots():
		if not is_instance_valid(r) or not r.is_alive:
			continue
		var rm := GameConfig.godot_to_rm(r.global_position)
		var pt := Vector2(rm.x * sx, (GameConfig.ARENA_HEIGHT - rm.y) * sy)
		var col := RED if r.team == "red" else BLUE
		var is_me: bool = (r == controlled_robot and not is_ob_mode)
		var rad := 5.6 if is_me else 4.3
		minimap_ctrl.draw_circle(pt, rad + 1.2, Color(0, 0, 0, 0.7))
		minimap_ctrl.draw_circle(pt, rad, col)
		if is_me:
			minimap_ctrl.draw_arc(pt, rad + 2.2, 0.0, TAU, 16, MINT, 1.5)
			var look_dir := Vector2(-sin(r.gimbal_yaw), -cos(r.gimbal_yaw))
			minimap_ctrl.draw_line(pt, pt + look_dir * 14.0, MINT, 2.2)
		if r.control_mode == "rl_ai" and (r.rl_has_spatial_target or r.rl_target_node_idx >= 0):
			var raw_tpos: Vector3 = r.rl_spatial_target_pos if r.rl_has_spatial_target else GameConfig.get_node_godot_pos_by_idx(r.rl_target_node_idx)
			var tpos := GameConfig.godot_to_rm(raw_tpos)
			var tpt := Vector2(tpos.x * sx, (GameConfig.ARENA_HEIGHT - tpos.y) * sy)
			minimap_ctrl.draw_line(pt, tpt, Color(1.0, 0.90, 0.25, 0.58), 1.4)
