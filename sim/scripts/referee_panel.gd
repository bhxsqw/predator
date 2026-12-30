extends Control
## RoboMaster Referee Console HUD (3rd-person spectator camera switcher + Dart & Radar controls).
## Matches the neutral matte-graphite Student Client style of arena_menu / operator_panels.

signal camera_target_requested(robot_id: String)

const PANEL_BG := Color("16191dee")
const INNER_BG := Color("101215")
const SURFACE := Color("202429")
const SURFACE_HI := Color("2b3036")
const PAPER := Color("f5f8f9")
const MUTED := Color("9aa1a8")
const DIM := Color("656c73")
const LINE := Color("34393f")
const LINE_HI := Color("4f5760")
const ICE := Color("a2e5ef")
const GOLD := Color("ffdb69")
const TEAM_RED := Color("ef3b30")
const TEAM_BLUE := Color("1fa4f5")
const ENABLED := Color("37ed9b")

const CAM_SLOTS := [
	["自由", ""],
	["红3", "red_leg_1"],
	["红4", "red_tunnel_1"],
	["红7", "red_sentry"],
	["蓝3", "blue_leg_1"],
	["蓝4", "blue_tunnel_1"],
	["蓝7", "blue_sentry"],
	["红1", "red_hero"],
	["蓝1", "blue_hero"],
]
const DART_TARGETS := [
	["自动 (优先前哨)", "auto"],
	["前哨站", "outpost"],
	["基地固定靶", "fixed"],
	["基地随机靶", "random_fixed"],
	["基地移动靶", "moving"],
]

var _body: PanelContainer
var _collapsed_btn: Button
var _cam_btns: Dictionary = {}
var _dart_mode_btns: Dictionary = {}
var _radar_mode_btns: Dictionary = {}
var _dart_target_opt: OptionButton
var _red_dart_lbl: Label
var _blue_dart_lbl: Label
var _red_radar_lbl: Label
var _blue_radar_lbl: Label
var _red_armor_btn: Button
var _blue_armor_btn: Button
var _active_cam_id := ""
var _collapsed := false
var _refresh_accum := 0.0
var _regular := SystemFont.new()
var _bold := SystemFont.new()
var _mono := SystemFont.new()

func _ready() -> void:
	var cjk := PackedStringArray(["Microsoft YaHei UI", "Microsoft YaHei", "PingFang SC", "Noto Sans CJK SC"])
	_regular.font_names = cjk
	_regular.font_weight = 500
	_bold.font_names = cjk
	_bold.font_weight = 700
	_mono.font_names = PackedStringArray(["Consolas", "JetBrains Mono", "DejaVu Sans Mono"])
	_mono.font_weight = 600
	mouse_filter = Control.MOUSE_FILTER_IGNORE
	set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	_build_ui()
	_refresh_status()

func _box(bg: Color, border := LINE, radius := 2, pad_x := 8, pad_y := 4) -> StyleBoxFlat:
	var s := StyleBoxFlat.new()
	s.bg_color = bg
	s.set_corner_radius_all(radius)
	s.border_color = border
	s.set_border_width_all(1 if border.a > 0.0 else 0)
	s.content_margin_left = pad_x
	s.content_margin_right = pad_x
	s.content_margin_top = pad_y
	s.content_margin_bottom = pad_y
	return s

func _lbl(parent: Node, text: String, px := 12, color := PAPER, font: Font = null) -> Label:
	var l := Label.new()
	l.text = text
	l.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	l.add_theme_font_size_override("font_size", px)
	l.add_theme_color_override("font_color", color)
	l.add_theme_font_override("font", font if font else _regular)
	parent.add_child(l)
	return l

func _btn(parent: Node, text: String, accent := Color.TRANSPARENT, height := 26, font_px := 12) -> Button:
	var b := Button.new()
	b.text = text
	b.custom_minimum_size.y = height
	b.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	b.mouse_default_cursor_shape = Control.CURSOR_POINTING_HAND
	b.focus_mode = Control.FOCUS_NONE
	var base := SURFACE if accent.a <= 0.0 else accent.darkened(0.32)
	var hover := SURFACE_HI if accent.a <= 0.0 else accent.darkened(0.14)
	var pressed := Color("17373f") if accent.a <= 0.0 else accent.darkened(0.45)
	var edge := LINE if accent.a <= 0.0 else accent.lightened(0.15)
	b.add_theme_stylebox_override("normal", _box(base, edge, 2, 6, 2))
	b.add_theme_stylebox_override("hover", _box(hover, LINE_HI if accent.a <= 0.0 else accent.lightened(0.3), 2, 6, 2))
	b.add_theme_stylebox_override("pressed", _box(pressed, ICE if accent.a <= 0.0 else accent, 2, 6, 2))
	b.add_theme_color_override("font_color", PAPER)
	b.add_theme_color_override("font_hover_color", PAPER)
	b.add_theme_color_override("font_pressed_color", PAPER)
	b.add_theme_font_size_override("font_size", font_px)
	b.add_theme_font_override("font", _bold if accent.a > 0.0 else _regular)
	parent.add_child(b)
	return b

func _row(parent: Node, gap := 5) -> HBoxContainer:
	var r := HBoxContainer.new()
	r.add_theme_constant_override("separation", gap)
	parent.add_child(r)
	return r

func _col(parent: Node, gap := 6) -> VBoxContainer:
	var c := VBoxContainer.new()
	c.add_theme_constant_override("separation", gap)
	parent.add_child(c)
	return c

func _divider(parent: Node) -> void:
	var d := ColorRect.new()
	d.color = LINE
	d.custom_minimum_size.y = 1
	d.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	parent.add_child(d)

func _build_ui() -> void:
	var shell := Control.new()
	shell.mouse_filter = Control.MOUSE_FILTER_IGNORE
	shell.anchor_left = 1.0
	shell.anchor_right = 1.0
	shell.anchor_top = 1.0
	shell.anchor_bottom = 1.0
	shell.offset_left = -356
	shell.offset_right = -16
	shell.offset_top = -476
	shell.offset_bottom = -16
	add_child(shell)

	_body = PanelContainer.new()
	var panel_style := _box(PANEL_BG, LINE_HI, 2, 14, 12)
	panel_style.shadow_color = Color(0, 0, 0, 0.5)
	panel_style.shadow_size = 12
	_body.add_theme_stylebox_override("panel", panel_style)
	_body.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	shell.add_child(_body)

	var top_bar := ColorRect.new()
	top_bar.color = GOLD
	top_bar.mouse_filter = Control.MOUSE_FILTER_IGNORE
	top_bar.anchor_left = 0.0
	top_bar.anchor_right = 1.0
	top_bar.anchor_top = 0.0
	top_bar.anchor_bottom = 0.0
	top_bar.offset_top = 0
	top_bar.offset_bottom = 2
	shell.add_child(top_bar)

	var root := _col(_body, 7)

	# Header
	var head := _row(root, 6)
	var badge := ColorRect.new()
	badge.color = GOLD
	badge.custom_minimum_size = Vector2(6, 14)
	badge.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	head.add_child(badge)
	_lbl(head, "裁判控制台", 14, PAPER, _bold)
	_lbl(head, "REFEREE", 11, GOLD, _mono).size_flags_horizontal = Control.SIZE_EXPAND_FILL
	var collapse := _btn(head, "收起 F9", Color.TRANSPARENT, 24, 11)
	collapse.size_flags_horizontal = Control.SIZE_SHRINK_END
	collapse.custom_minimum_size.x = 64
	collapse.pressed.connect(toggle_collapsed)

	_divider(root)

	# Section 1: 3rd-person camera switcher
	_lbl(root, "第三视角切换 (0 自由 / 1–6 跟随 / 7、8 英雄)", 11, MUTED, _bold)
	var cam_row := _row(root, 4)
	for slot in CAM_SLOTS:
		var label_txt: String = slot[0]
		var rid: String = slot[1]
		var b := _btn(cam_row, label_txt, Color.TRANSPARENT, 25, 11)
		b.pressed.connect(func() -> void:
			set_active_camera_id(rid)
			camera_target_requested.emit(rid)
		)
		_cam_btns[rid] = b

	_divider(root)

	# Section 2: Dart control
	var dart_head := _row(root, 6)
	_lbl(dart_head, "飞镖系统裁定", 12, PAPER, _bold).size_flags_horizontal = Control.SIZE_EXPAND_FILL
	for m in [["裁判手动", "referee"], ["自动", "auto"], ["关闭", "off"]]:
		var mb := _btn(dart_head, m[0], Color.TRANSPARENT, 22, 11)
		mb.size_flags_horizontal = Control.SIZE_SHRINK_END
		mb.custom_minimum_size.x = 58 if m[1] == "referee" else 40
		mb.pressed.connect(func() -> void:
			NetworkManager.send_referee_command("set_modes", {"dart_mode": m[1], "radar_mode": MatchRules.radar_control_mode})
		)
		_dart_mode_btns[m[1]] = mb

	var tgt_row := _row(root, 6)
	_lbl(tgt_row, "目标", 11, MUTED)
	_dart_target_opt = OptionButton.new()
	for t in DART_TARGETS:
		_dart_target_opt.add_item(t[0])
	_dart_target_opt.custom_minimum_size.y = 26
	_dart_target_opt.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_dart_target_opt.focus_mode = Control.FOCUS_NONE
	_dart_target_opt.add_theme_stylebox_override("normal", _box(INNER_BG, LINE, 2, 8, 2))
	_dart_target_opt.add_theme_stylebox_override("hover", _box(SURFACE, LINE_HI, 2, 8, 2))
	_dart_target_opt.add_theme_font_size_override("font_size", 11)
	_dart_target_opt.add_theme_color_override("font_color", PAPER)
	tgt_row.add_child(_dart_target_opt)

	var red_dart_row := _row(root, 5)
	_red_dart_lbl = _lbl(red_dart_row, "红飞镖 4/4", 12, Color("ff8078"), _mono)
	_red_dart_lbl.custom_minimum_size.x = 84
	_btn(red_dart_row, "发射命中", TEAM_RED, 26, 11).pressed.connect(func() -> void:
		NetworkManager.send_referee_command("dart_fire", {"team": "red", "hit": true, "target": _selected_dart_target()})
	)
	_btn(red_dart_row, "未命中", Color.TRANSPARENT, 26, 11).pressed.connect(func() -> void:
		NetworkManager.send_referee_command("dart_fire", {"team": "red", "hit": false, "target": _selected_dart_target()})
	)
	var red_reload := _btn(red_dart_row, "+4", Color.TRANSPARENT, 26, 11)
	red_reload.size_flags_horizontal = Control.SIZE_SHRINK_END
	red_reload.custom_minimum_size.x = 32
	red_reload.pressed.connect(func() -> void:
		NetworkManager.send_referee_command("dart_refill", {"team": "red", "count": 4})
	)

	var blue_dart_row := _row(root, 5)
	_blue_dart_lbl = _lbl(blue_dart_row, "蓝飞镖 4/4", 12, Color("70c4ff"), _mono)
	_blue_dart_lbl.custom_minimum_size.x = 84
	_btn(blue_dart_row, "发射命中", TEAM_BLUE, 26, 11).pressed.connect(func() -> void:
		NetworkManager.send_referee_command("dart_fire", {"team": "blue", "hit": true, "target": _selected_dart_target()})
	)
	_btn(blue_dart_row, "未命中", Color.TRANSPARENT, 26, 11).pressed.connect(func() -> void:
		NetworkManager.send_referee_command("dart_fire", {"team": "blue", "hit": false, "target": _selected_dart_target()})
	)
	var blue_reload := _btn(blue_dart_row, "+4", Color.TRANSPARENT, 26, 11)
	blue_reload.size_flags_horizontal = Control.SIZE_SHRINK_END
	blue_reload.custom_minimum_size.x = 32
	blue_reload.pressed.connect(func() -> void:
		NetworkManager.send_referee_command("dart_refill", {"team": "blue", "count": 4})
	)

	_divider(root)

	# Section 3: Radar Double Vulnerability control
	var radar_head := _row(root, 6)
	_lbl(radar_head, "雷达双倍易伤", 12, PAPER, _bold).size_flags_horizontal = Control.SIZE_EXPAND_FILL
	for m in [["裁判手动", "referee"], ["自动", "auto"], ["关闭", "off"]]:
		var mb := _btn(radar_head, m[0], Color.TRANSPARENT, 22, 11)
		mb.size_flags_horizontal = Control.SIZE_SHRINK_END
		mb.custom_minimum_size.x = 58 if m[1] == "referee" else 40
		mb.pressed.connect(func() -> void:
			NetworkManager.send_referee_command("set_modes", {"dart_mode": MatchRules.dart_control_mode, "radar_mode": m[1]})
		)
		_radar_mode_btns[m[1]] = mb

	var red_radar_row := _row(root, 5)
	_red_radar_lbl = _lbl(red_radar_row, "红雷达 · 待机", 11, Color("ff8078"), _mono)
	_red_radar_lbl.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	var red_r_on := _btn(red_radar_row, "开30s(蓝易伤)", TEAM_RED, 26, 11)
	red_r_on.size_flags_horizontal = Control.SIZE_SHRINK_END
	red_r_on.custom_minimum_size.x = 104
	red_r_on.pressed.connect(func() -> void:
		NetworkManager.send_referee_command("radar_start", {"team": "red", "duration": 30.0})
	)
	var red_r_off := _btn(red_radar_row, "停", Color.TRANSPARENT, 26, 11)
	red_r_off.size_flags_horizontal = Control.SIZE_SHRINK_END
	red_r_off.custom_minimum_size.x = 32
	red_r_off.pressed.connect(func() -> void:
		NetworkManager.send_referee_command("radar_stop", {"team": "red"})
	)

	var blue_radar_row := _row(root, 5)
	_blue_radar_lbl = _lbl(blue_radar_row, "蓝雷达 · 待机", 11, Color("70c4ff"), _mono)
	_blue_radar_lbl.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	var blue_r_on := _btn(blue_radar_row, "开30s(红易伤)", TEAM_BLUE, 26, 11)
	blue_r_on.size_flags_horizontal = Control.SIZE_SHRINK_END
	blue_r_on.custom_minimum_size.x = 104
	blue_r_on.pressed.connect(func() -> void:
		NetworkManager.send_referee_command("radar_start", {"team": "blue", "duration": 30.0})
	)
	var blue_r_off := _btn(blue_radar_row, "停", Color.TRANSPARENT, 26, 11)
	blue_r_off.size_flags_horizontal = Control.SIZE_SHRINK_END
	blue_r_off.custom_minimum_size.x = 32
	blue_r_off.pressed.connect(func() -> void:
		NetworkManager.send_referee_command("radar_stop", {"team": "blue"})
	)

	_divider(root)

	# Section 4: Quick Arena Events (Energy Mechanism & Base Armor)
	_lbl(root, "能量机关与基地护甲", 11, MUTED, _bold)
	var rune_row := _row(root, 4)
	_btn(rune_row, "红小符", Color.TRANSPARENT, 24, 11).pressed.connect(func() -> void:
		NetworkManager.send_referee_command("rune_open", {"team": "red", "large": false})
	)
	_btn(rune_row, "红大符", Color.TRANSPARENT, 24, 11).pressed.connect(func() -> void:
		NetworkManager.send_referee_command("rune_open", {"team": "red", "large": true})
	)
	_btn(rune_row, "蓝小符", Color.TRANSPARENT, 24, 11).pressed.connect(func() -> void:
		NetworkManager.send_referee_command("rune_open", {"team": "blue", "large": false})
	)
	_btn(rune_row, "蓝大符", Color.TRANSPARENT, 24, 11).pressed.connect(func() -> void:
		NetworkManager.send_referee_command("rune_open", {"team": "blue", "large": true})
	)

	var armor_row := _row(root, 6)
	_red_armor_btn = _btn(armor_row, "红基地护甲: 闭合", Color.TRANSPARENT, 24, 11)
	_red_armor_btn.pressed.connect(func() -> void:
		NetworkManager.send_referee_command("base_armor", {"team": "red"})
	)
	_blue_armor_btn = _btn(armor_row, "蓝基地护甲: 闭合", Color.TRANSPARENT, 24, 11)
	_blue_armor_btn.pressed.connect(func() -> void:
		NetworkManager.send_referee_command("base_armor", {"team": "blue"})
	)

	var tip := _lbl(root, "右键拖动转视角 · WASD/EC 自由飞行 · F9 折叠", 11, DIM)
	tip.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER

	# Collapsed pill
	_collapsed_btn = _btn(self, "展开裁判面板 (F9)", Color.TRANSPARENT, 32, 12)
	_collapsed_btn.anchor_left = 1.0
	_collapsed_btn.anchor_right = 1.0
	_collapsed_btn.anchor_top = 1.0
	_collapsed_btn.anchor_bottom = 1.0
	_collapsed_btn.offset_left = -168
	_collapsed_btn.offset_right = -16
	_collapsed_btn.offset_top = -48
	_collapsed_btn.offset_bottom = -16
	_collapsed_btn.add_theme_stylebox_override("normal", _box(PANEL_BG, GOLD, 2, 10, 4))
	_collapsed_btn.add_theme_color_override("font_color", GOLD)
	_collapsed_btn.visible = false
	_collapsed_btn.pressed.connect(toggle_collapsed)

func _selected_dart_target() -> String:
	var idx := _dart_target_opt.selected
	if idx >= 0 and idx < DART_TARGETS.size():
		return DART_TARGETS[idx][1]
	return "auto"

func toggle_collapsed() -> void:
	_collapsed = not _collapsed
	_body.get_parent().visible = not _collapsed
	_collapsed_btn.visible = _collapsed

func set_active_camera_id(rid: String) -> void:
	_active_cam_id = rid
	for k in _cam_btns:
		var b: Button = _cam_btns[k]
		b.visible = not k.ends_with("_hero") or MatchRules.robots.has(k)
		var active: bool = k == _active_cam_id
		var tint := GOLD if k == "" else (TEAM_RED if k.begins_with("red") else TEAM_BLUE)
		b.add_theme_stylebox_override("normal", _box(Color("242b33") if active else SURFACE, tint if active else LINE, 2, 4, 2))
		b.add_theme_color_override("font_color", PAPER if active else MUTED)

func _highlight_mode_group(btns: Dictionary, current_mode: String) -> void:
	for k in btns:
		var b: Button = btns[k]
		var active: bool = k == current_mode
		b.add_theme_stylebox_override("normal", _box(Color("17373f") if active else INNER_BG, ICE if active else LINE, 2, 4, 2))
		b.add_theme_color_override("font_color", PAPER if active else MUTED)

func _process(delta: float) -> void:
	if not visible:
		return
	_refresh_accum += delta
	if _refresh_accum < 0.15:
		return
	_refresh_accum = 0.0
	_refresh_status()

func refresh_now() -> void:
	_refresh_accum = 0.0
	_refresh_status()

func _refresh_status() -> void:
	if not is_instance_valid(_red_dart_lbl):
		return
	var rs: Dictionary = MatchRules.team_state.get("red", {})
	var bs: Dictionary = MatchRules.team_state.get("blue", {})
	_red_dart_lbl.text = "红飞镖 %d/4" % int(rs.get("dart_ammo_rem", 0))
	_blue_dart_lbl.text = "蓝飞镖 %d/4" % int(bs.get("dart_ammo_rem", 0))
	var r_rad := float(rs.get("radar_dbl_active_s", 0.0))
	var b_rad := float(bs.get("radar_dbl_active_s", 0.0))
	_red_radar_lbl.text = ("红雷达 · 生效 %ds" % ceili(r_rad)) if r_rad > 0.05 else "红雷达 · 待机"
	_blue_radar_lbl.text = ("蓝雷达 · 生效 %ds" % ceili(b_rad)) if b_rad > 0.05 else "蓝雷达 · 待机"
	_red_radar_lbl.add_theme_color_override("font_color", ENABLED if r_rad > 0.05 else Color("ff8078"))
	_blue_radar_lbl.add_theme_color_override("font_color", ENABLED if b_rad > 0.05 else Color("70c4ff"))
	var r_open := bool(rs.get("base_armor_open", false))
	var b_open := bool(bs.get("base_armor_open", false))
	_red_armor_btn.text = "红基地甲: " + ("展开" if r_open else "闭合")
	_blue_armor_btn.text = "蓝基地甲: " + ("展开" if b_open else "闭合")
	_highlight_mode_group(_dart_mode_btns, MatchRules.dart_control_mode)
	_highlight_mode_group(_radar_mode_btns, MatchRules.radar_control_mode)
	set_active_camera_id(_active_cam_id)
