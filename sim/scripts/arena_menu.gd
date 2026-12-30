extends RefCounted
## RoboMaster RMUC 2027 Student Client style lobby, LAN waiting room, and settings UI.
## Matches the neutral matte-graphite palette and typography of operator_hud / supply_bg2024.
## The game controller (main.gd) owns all match callbacks.

const INK := Color("0c0e10")
const BAR_BG := Color("111316ee")
const PANEL_BG := Color("181b1ef2")
const INNER_BG := Color("111316")
const SURFACE := Color("202428")
const SURFACE_HI := Color("2a2f35")
const PAPER := Color("f5f8f9")
const MUTED := Color("9aa1a8")
const DIM := Color("666d74")
const LINE := Color("34393f")
const LINE_HI := Color("4e565f")
const ICE := Color("a2e5ef")
const GOLD := Color("ffdb69")
const CLIENT_OK := Color("17373f")
const CLIENT_OK_HI := Color("204b56")
const CLIENT_OK_EDGE := Color("4a8894")
const TEAM_RED := Color("ef3b30")
const TEAM_BLUE := Color("1fa4f5")
const ENABLED := Color("37ed9b")

const Portraits = preload("res://scripts/robot_portraits.gd")
const ICONS := {
	"pilot": "M12 2v5m0 10v5M2 12h5m10 0h5M20 12a8 8 0 1 1-16 0 8 8 0 1 1 16 0M11 12h2",
	"watch": "M2 12Q12-2 22 12 12 26 2 12z M15.5 12a3.5 3.5 0 1 1-7 0 3.5 3.5 0 1 1 7 0",
	"ref": "M12 3l8 4v5c0 5-3.5 8.5-8 10-4.5-1.5-8-5-8-10V7l8-4z M9 12l2 2 4-4",
	"screen": "M3 4h18v13H3z M12 17v3 M8 20h8",
	"lan": "M9 3h6v5H9z M12 8v4 M5 16v-4h14v4 M2 16h6v5H2z M16 16h6v5h-6z",
	"full": "M4 9V4h5 M15 4h5v5 M20 15v5h-5 M9 20H4v-5",
	"settings": "M3 6h4 M11 6h10 M3 12h10 M17 12h4 M3 18h5 M12 18h9 M11 6a2 2 0 1 1-4 0 2 2 0 1 1 4 0 M17 12a2 2 0 1 1-4 0 2 2 0 1 1 4 0 M12 18a2 2 0 1 1-4 0 2 2 0 1 1 4 0",
	"arrow": "M4 12h15 M13 6l6 6-6 6",
	"cube": "M3 7l9-5 9 5v10l-9 5-9-5z M3 7l9 5 9-5 M12 12v10",
	"plan": "M3 5h18v14H3z M12 5v14 M3 9h4v6H3 M21 9h-4v6h4",
	"close": "M5 5l14 14 M19 5L5 19",
}
const ROLE_SPECS := {
	"leg_infantry": "HP 200  ·  17mm 发射机构  ·  轮腿跃障 / 跳跃上阶",
	"tunnel_infantry": "HP 200  ·  17mm 发射机构  ·  260mm 低姿过洞",
	"tunnel_sentry": "HP 400  ·  自主哨兵底盘  ·  260mm 过洞 / 6 姿态",
}

var operator_tab: Button
var observer_tab: Button
var referee_tab: Button
var lan_tab: Button
var plan_button: Button
var preview: Camera3D

var _root: Control
var _console_shell: Control
var _room_shell: Control
var _local: VBoxContainer
var _network: VBoxContainer
var _seats: Array[Button] = []
var _back: Button
var _back_room: Button
var _rematch: Button
var _start_btn: Button
var _join_btn: Button
var _console_top_bar: ColorRect
var _spec_lbl: Label
var _team_index := 0
var _group := ButtonGroup.new()
var _icons := {}
var _regular := SystemFont.new()
var _bold := SystemFont.new()
var _display := SystemFont.new()
var _mono := SystemFont.new()
var _view_tween: Tween
var _plan_weight := 0.0

# LAN Room UI widgets
var _room_meta_lbl: Label
var _room_seat_btns: Dictionary = {} # "red:leg_infantry" -> Button
var _room_seat_tags: Dictionary = {} # "red:leg_infantry" -> Label
var _room_ref_btn: Button
var _room_ref_lbl: Label
var _room_ob_btn: Button
var _room_ob_lbl: Label
var _room_dart_btns: Dictionary = {}
var _room_radar_btns: Dictionary = {}
var _room_fill_ai: CheckBox
var _room_start_btn: Button
var _room_wait_lbl: Label
var _room_self_lbl: Label

func _init() -> void:
	var cjk_stack := PackedStringArray(["Microsoft YaHei UI", "Microsoft YaHei", "PingFang SC", "Noto Sans CJK SC", "WenQuanYi Micro Hei"])
	_regular.font_names = cjk_stack
	_regular.font_weight = 500
	_regular.subpixel_positioning = TextServer.SUBPIXEL_POSITIONING_AUTO
	_regular.hinting = TextServer.HINTING_LIGHT
	_bold.font_names = cjk_stack
	_bold.font_weight = 700
	_bold.subpixel_positioning = TextServer.SUBPIXEL_POSITIONING_AUTO
	_bold.hinting = TextServer.HINTING_LIGHT
	_display.font_names = PackedStringArray(["Bahnschrift", "Segoe UI", "Arial"])
	_display.font_weight = 700
	_display.subpixel_positioning = TextServer.SUBPIXEL_POSITIONING_AUTO
	_display.hinting = TextServer.HINTING_LIGHT
	_display.fallbacks = [_bold]
	_mono.font_names = PackedStringArray(["Consolas", "JetBrains Mono", "DejaVu Sans Mono"])
	_mono.font_weight = 600
	_mono.subpixel_positioning = TextServer.SUBPIXEL_POSITIONING_AUTO

func _icon(path: String, px := 16) -> Texture2D:
	var key := path + str(px)
	if not _icons.has(key):
		var source := '<svg xmlns="http://www.w3.org/2000/svg" width="%d" height="%d" viewBox="0 0 24 24"><path fill="none" stroke="white" stroke-linecap="square" stroke-linejoin="miter" stroke-width="1.8" d="%s"/></svg>' % [px, px, ICONS.get(path, path)]
		var image := Image.new()
		image.load_svg_from_string(source)
		_icons[key] = ImageTexture.create_from_image(image)
	return _icons[key]

func _box(bg: Color, border := Color.TRANSPARENT, radius := 2, pad_x := 0, pad_y := 0) -> StyleBoxFlat:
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

func _accent_box(bg: Color, border: Color, accent: Color, side: String, thickness := 2, pad_x := 10, pad_y := 0) -> StyleBoxFlat:
	var s := _box(bg, border, 2, pad_x, pad_y)
	s.set_border_width_all(1)
	s.border_color = border
	if side == "top":
		s.border_width_top = thickness
		s.border_color = accent
	elif side == "bottom":
		s.border_width_bottom = thickness
		s.border_color = accent
	elif side == "left":
		s.border_width_left = thickness
		s.border_color = accent
	return s

func _active_accent() -> Color:
	if is_instance_valid(referee_tab) and referee_tab.button_pressed:
		return GOLD
	if is_instance_valid(observer_tab) and observer_tab.button_pressed:
		return CLIENT_OK_EDGE
	return TEAM_RED if _team_index == 0 else TEAM_BLUE

func _label(parent: Node, txt: String, px: int, color := PAPER, font: Font = null) -> Label:
	var label := Label.new()
	label.text = txt
	label.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	label.add_theme_color_override("font_color", color)
	label.add_theme_font_size_override("font_size", px)
	if font:
		label.add_theme_font_override("font", font)
	parent.add_child(label)
	return label

func _row(parent: Node, gap := 8) -> HBoxContainer:
	var row := HBoxContainer.new()
	row.add_theme_constant_override("separation", gap)
	parent.add_child(row)
	return row

func _column(parent: Node, gap := 10) -> VBoxContainer:
	var col := VBoxContainer.new()
	col.add_theme_constant_override("separation", gap)
	parent.add_child(col)
	return col

func _divider(parent: Node, color := LINE) -> ColorRect:
	var rule := ColorRect.new()
	rule.color = color
	rule.custom_minimum_size.y = 1
	rule.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	parent.add_child(rule)
	return rule

func _space(parent: Node, height: int) -> void:
	var gap := Control.new()
	gap.custom_minimum_size.y = height
	parent.add_child(gap)

func _style_button(btn: Button, mode: String) -> void:
	var primary := mode == "primary"
	var quiet := mode == "subtle"
	var seg := mode == "seg"
	var mode_tab := mode == "mode"
	var base := CLIENT_OK if primary else (Color.TRANSPARENT if quiet or seg else SURFACE)
	var hover := CLIENT_OK_HI if primary else SURFACE_HI
	var active := Color("122c33") if primary else Color("273036")
	var fg := PAPER if primary else (MUTED if seg or quiet else PAPER)
	var edge := CLIENT_OK_EDGE if primary else (Color.TRANSPARENT if quiet or seg else LINE)
	var pad := 6 if quiet else (8 if seg else 10)
	btn.add_theme_stylebox_override("normal", _box(base, edge, 2, pad))
	btn.add_theme_stylebox_override("hover", _box(hover, LINE_HI if not primary else ICE, 2, pad))
	if seg or mode_tab:
		btn.add_theme_stylebox_override("pressed", _accent_box(Color("222c31"), LINE_HI, ICE, "bottom", 2, pad))
		btn.add_theme_stylebox_override("hover_pressed", _accent_box(Color("28343a"), LINE_HI, ICE, "bottom", 2, pad))
	else:
		btn.add_theme_stylebox_override("pressed", _box(active, CLIENT_OK_EDGE if primary else LINE_HI, 2, pad))
		btn.add_theme_stylebox_override("hover_pressed", _box(active.lightened(0.05), ICE, 2, pad))
	btn.add_theme_stylebox_override("focus", _box(Color.TRANSPARENT, Color(ICE, 0.65), 2))
	for prefix in ["font_", "icon_"]:
		btn.add_theme_color_override(prefix + "normal_color" if prefix == "icon_" else "font_color", fg)
		btn.add_theme_color_override(prefix + "hover_color", PAPER)
		btn.add_theme_color_override(prefix + "pressed_color", PAPER)
		btn.add_theme_color_override(prefix + "hover_pressed_color", PAPER)
	btn.add_theme_font_size_override("font_size", 16 if primary else (13 if seg else 14))
	btn.add_theme_font_override("font", _bold if primary or mode_tab else _regular)
	btn.add_theme_constant_override("h_separation", 6)
	btn.mouse_default_cursor_shape = Control.CURSOR_POINTING_HAND

func _style_launch_button(btn: Button, accent: Color) -> void:
	if not is_instance_valid(btn):
		return
	var is_ref := is_instance_valid(referee_tab) and referee_tab.button_pressed
	var is_ob := is_instance_valid(observer_tab) and observer_tab.button_pressed
	var base := Color("4f3e12") if is_ref else (CLIENT_OK if is_ob else accent.darkened(0.22))
	var hover := Color("695318") if is_ref else (CLIENT_OK_HI if is_ob else accent.darkened(0.08))
	var pressed := Color("3b2e0d") if is_ref else (Color("10282e") if is_ob else accent.darkened(0.34))
	var border := GOLD if is_ref else (CLIENT_OK_EDGE if is_ob else accent.lightened(0.18))
	btn.add_theme_stylebox_override("normal", _box(base, border, 2, 16))
	btn.add_theme_stylebox_override("hover", _box(hover, border.lightened(0.15), 2, 16))
	btn.add_theme_stylebox_override("pressed", _box(pressed, border, 2, 16))
	btn.add_theme_stylebox_override("hover_pressed", _box(pressed, border, 2, 16))
	for prefix in ["font_", "icon_"]:
		btn.add_theme_color_override(prefix + "normal_color" if prefix == "icon_" else "font_color", PAPER)
		btn.add_theme_color_override(prefix + "hover_color", PAPER)
		btn.add_theme_color_override(prefix + "pressed_color", PAPER)
		btn.add_theme_color_override(prefix + "hover_pressed_color", PAPER)

func _button(parent: Node, txt: String, icon_name := "", mode := "", height := 36) -> Button:
	var btn := Button.new()
	btn.text = txt
	btn.custom_minimum_size.y = height
	btn.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	if icon_name != "":
		btn.icon = _icon(icon_name)
	_style_button(btn, mode)
	parent.add_child(btn)
	return btn

func _tab(parent: Node, group: ButtonGroup, txt: String, icon_name: String, mode := "seg", height := 32) -> Button:
	var btn := _button(parent, txt, icon_name, mode, height)
	btn.toggle_mode = true
	btn.button_group = group
	return btn

func _input_field(parent: Node) -> LineEdit:
	var line := LineEdit.new()
	line.custom_minimum_size.y = 38
	line.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	line.add_theme_stylebox_override("normal", _box(INNER_BG, LINE, 2, 12))
	line.add_theme_stylebox_override("focus", _box(Color("14181c"), CLIENT_OK_EDGE, 2, 12))
	line.add_theme_color_override("font_color", PAPER)
	line.add_theme_color_override("caret_color", ICE)
	line.add_theme_color_override("selection_color", Color("254852"))
	line.add_theme_font_override("font", _mono)
	line.add_theme_font_size_override("font_size", 14)
	parent.add_child(line)
	return line

func _option(parent: Node, names: Array) -> OptionButton:
	var opt := OptionButton.new()
	for item in names:
		opt.add_item(item)
	opt.custom_minimum_size.y = 32
	opt.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_style_button(opt, "")
	opt.add_theme_font_override("font", _bold)
	opt.add_theme_font_size_override("font_size", 13)
	var popup := opt.get_popup()
	popup.add_theme_stylebox_override("panel", _box(Color("16191c"), LINE_HI, 2, 8, 6))
	popup.add_theme_constant_override("v_separation", 10)
	popup.add_theme_font_override("font", _regular)
	popup.add_theme_font_size_override("font_size", 14)
	parent.add_child(opt)
	return opt

func _theme() -> Theme:
	var t := Theme.new()
	t.default_font = _regular
	t.default_font_size = 14
	return t

func build_lobby(host: Node) -> void:
	host.lobby_layer = CanvasLayer.new()
	host.lobby_layer.name = "LobbyUI"
	host.add_child(host.lobby_layer)
	_root = Control.new()
	_root.theme = _theme()
	host.lobby_layer.add_child(_root)
	_root.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	# Independent camera keeps preview controls out of the spectator state.
	preview = Camera3D.new()
	preview.name = "ArenaPreview"
	preview.cull_mask &= ~preload("res://scripts/venue.gd").ROOM_LAYER
	preview.projection = Camera3D.PROJECTION_ORTHOGONAL
	host.add_child(preview)
	preview.make_current()
	_root.resized.connect(_frame_preview)
	_frame_preview()
	_background()
	_header(host)
	_build_console(host)
	_build_room_panel(host)
	_field_footer(host)
	_apply_faction_theme(host)
	_refresh_spec_line()

func _build_console(host: Node) -> void:
	_console_shell = Control.new()
	_console_shell.anchor_left = 0.0
	_console_shell.anchor_right = 0.0
	_console_shell.anchor_top = 0.5
	_console_shell.anchor_bottom = 0.5
	_console_shell.offset_left = 36
	_console_shell.offset_right = 456
	_console_shell.offset_top = -242
	_console_shell.offset_bottom = 242
	_root.add_child(_console_shell)

	var frame := PanelContainer.new()
	var frame_style := _box(PANEL_BG, LINE, 2, 22, 20)
	frame_style.shadow_color = Color(0, 0, 0, 0.48)
	frame_style.shadow_size = 14
	frame.add_theme_stylebox_override("panel", frame_style)
	frame.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	_console_shell.add_child(frame)

	_console_top_bar = ColorRect.new()
	_console_top_bar.color = TEAM_RED
	_console_top_bar.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_console_top_bar.anchor_left = 0.0
	_console_top_bar.anchor_right = 1.0
	_console_top_bar.anchor_top = 0.0
	_console_top_bar.anchor_bottom = 0.0
	_console_top_bar.offset_top = 0
	_console_top_bar.offset_bottom = 2
	_console_shell.add_child(_console_top_bar)

	var panel := _column(frame, 0)

	# Section 1: Header + Local / LAN segmented switch
	var header := _row(panel, 8)
	header.alignment = BoxContainer.ALIGNMENT_CENTER
	var title_col := _column(header, 1)
	title_col.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_label(title_col, "出战配置", 19, PAPER, _bold)
	_label(title_col, "RMUC 2027  ·  3V3 ARENA", 11, DIM, _mono)

	var net_wrap := PanelContainer.new()
	net_wrap.add_theme_stylebox_override("panel", _box(INNER_BG, LINE, 2, 2, 2))
	net_wrap.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	header.add_child(net_wrap)
	var net_row := _row(net_wrap, 2)
	var group := ButtonGroup.new()
	var local_tab := _tab(net_row, group, "本地练习", "screen", "seg", 28)
	local_tab.button_pressed = true
	lan_tab = _tab(net_row, group, "局域网", "lan", "seg", 28)
	for tab in [local_tab, lan_tab]:
		tab.size_flags_horizontal = Control.SIZE_SHRINK_END

	_space(panel, 14)
	_divider(panel)
	_space(panel, 14)

	# Section 2: Operator / Referee / Observer mode switch
	var modes := _row(panel, 6)
	var views := ButtonGroup.new()
	operator_tab = _tab(modes, views, "第一人称操作", "pilot", "mode", 40)
	referee_tab = _tab(modes, views, "裁判视角", "ref", "mode", 40)
	observer_tab = _tab(modes, views, "自由观战", "watch", "mode", 40)
	operator_tab.button_pressed = true
	for t in [operator_tab, referee_tab, observer_tab]:
		t.add_theme_font_size_override("font_size", 13)

	_space(panel, 14)

	# Section 3: Team + Vehicle unit cards + spec readout
	var roles := _column(panel, 10)
	var lineup := _row(roles, 8)
	lineup.alignment = BoxContainer.ALIGNMENT_CENTER
	_label(lineup, "阵营与机器人", 13, MUTED, _bold).size_flags_horizontal = Control.SIZE_EXPAND_FILL
	host.team_opt = _option(lineup, ["红方  RED", "蓝方  BLUE"])
	host.team_opt.custom_minimum_size = Vector2(124, 30)
	host.team_opt.size_flags_horizontal = Control.SIZE_SHRINK_END
	host.team_opt.item_selected.connect(_team_color.bind(host))
	_create_roles(roles)

	var spec_box := PanelContainer.new()
	spec_box.add_theme_stylebox_override("panel", _box(INNER_BG, LINE, 2, 12, 8))
	roles.add_child(spec_box)
	_spec_lbl = _label(spec_box, "", 12, MUTED, _mono)
	_spec_lbl.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER

	# Section 3b: Observer / Referee controls guide
	var controls := _column(panel, 8)
	controls.hide()
	var guide_title := _label(controls, "自由观战快捷键", 13, MUTED, _bold)
	var guide_box := PanelContainer.new()
	guide_box.add_theme_stylebox_override("panel", _box(INNER_BG, LINE, 2, 14, 12))
	controls.add_child(guide_box)
	var guide_col := _column(guide_box, 9)
	var guide_desc := _label(guide_col, "", 12, GOLD)
	guide_desc.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	guide_desc.visible = false
	for action in [["移动镜头", "W A S D"], ["升高 / 降低", "E / C"], ["旋转视角", "鼠标 / 右键拖动"], ["接管 / 跟随", "F3 / 1–6"]]:
		var row := _row(guide_col, 8)
		_label(row, action[0], 13, MUTED).size_flags_horizontal = Control.SIZE_EXPAND_FILL
		var cap := PanelContainer.new()
		cap.add_theme_stylebox_override("panel", _box(SURFACE, LINE_HI, 2, 8, 2))
		row.add_child(cap)
		_label(cap, action[1], 12, PAPER, _mono)

	var flex := Control.new()
	flex.size_flags_vertical = Control.SIZE_EXPAND_FILL
	panel.add_child(flex)

	_divider(panel)
	_space(panel, 14)

	# Section 4: Local launch vs LAN connect
	_local = _column(panel, 9)
	_start_btn = _button(_local, "进入对战", "arrow", "primary", 46)
	_start_btn.icon_alignment = HORIZONTAL_ALIGNMENT_RIGHT
	_start_btn.pressed.connect(host._on_start_singleplayer)
	var hint := _label(_local, "O 补弹 · 按住 Shift 小陀螺 · Esc 退全屏/释鼠标 · F12 帮助", 12, DIM)
	hint.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER

	var refresh_mode := func(_pressed: bool) -> void:
		var observing: bool = observer_tab.button_pressed
		var ref_mode: bool = referee_tab.button_pressed
		roles.visible = not observing and not ref_mode
		controls.visible = observing or ref_mode
		guide_title.text = "裁判第三视角与控制权限" if ref_mode else "自由观战快捷键"
		guide_desc.visible = ref_mode
		guide_desc.text = "裁判可自由飞行或按 1-6 跟随任意车辆，并实时判定飞镖命中/脱靶、开启雷达双倍易伤及能量机关。"
		if ref_mode:
			hint.text = "右键拖动转视角 · 0/1-6 切换镜头 · F9 折叠裁判台"
			_start_btn.text = "以裁判身份进入"
		elif observing:
			hint.text = "F3 接管车辆 · Esc 退全屏/释鼠标 · P 打开设置"
			_start_btn.text = "开始观战"
		else:
			hint.text = "O 补弹 · 按住 Shift 小陀螺 · Esc 退全屏/释鼠标 · F12 帮助"
			_start_btn.text = "进入对战"
		_apply_faction_theme(host)
		host._refresh_lobby_status()
	observer_tab.toggled.connect(refresh_mode)
	referee_tab.toggled.connect(refresh_mode)
	operator_tab.toggled.connect(refresh_mode)

	_network = _column(panel, 10)
	_network.hide()
	var lan_head := _row(_network, 6)
	_label(lan_head, "房主 IP 地址", 13, MUTED, _bold).size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_label(lan_head, "PORT 19826", 12, ICE, _mono)
	host.ip_edit = _input_field(_network)
	host.ip_edit.text = "127.0.0.1"
	host.ip_edit.placeholder_text = "192.168.1.100"
	host.ip_edit.text_submitted.connect(func(_value: String) -> void: host._on_join_lan())
	var actions := _row(_network, 8)
	_button(actions, "创建房间", "lan", "", 42).pressed.connect(host._on_host_lan)
	_join_btn = _button(actions, "加入房间", "arrow", "primary", 42)
	_join_btn.pressed.connect(host._on_join_lan)
	var lan_hint := _label(_network, "创建/加入后先进入准备房间，可自由选红蓝车与裁判方", 12, DIM)
	lan_hint.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER

	lan_tab.toggled.connect(func(lan: bool) -> void:
		_local.visible = not lan
		_network.visible = lan
		host._refresh_lobby_status()
	)

func _build_room_panel(host: Node) -> void:
	_room_shell = Control.new()
	_room_shell.visible = false
	_room_shell.anchor_left = 0.5
	_room_shell.anchor_right = 0.5
	_room_shell.anchor_top = 0.5
	_room_shell.anchor_bottom = 0.5
	_room_shell.offset_left = -396
	_room_shell.offset_right = 396
	_room_shell.offset_top = -272
	_room_shell.offset_bottom = 272
	_root.add_child(_room_shell)

	var frame := PanelContainer.new()
	var frame_style := _box(Color("16191df7"), LINE_HI, 2, 24, 20)
	frame_style.shadow_color = Color(0, 0, 0, 0.6)
	frame_style.shadow_size = 18
	frame.add_theme_stylebox_override("panel", frame_style)
	frame.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	_room_shell.add_child(frame)

	# Dual Red/Blue top strip
	var top_red := ColorRect.new()
	top_red.color = TEAM_RED
	top_red.mouse_filter = Control.MOUSE_FILTER_IGNORE
	top_red.anchor_left = 0.0
	top_red.anchor_right = 0.5
	top_red.offset_top = 0
	top_red.offset_bottom = 2
	_room_shell.add_child(top_red)
	var top_blue := ColorRect.new()
	top_blue.color = TEAM_BLUE
	top_blue.mouse_filter = Control.MOUSE_FILTER_IGNORE
	top_blue.anchor_left = 0.5
	top_blue.anchor_right = 1.0
	top_blue.offset_top = 0
	top_blue.offset_bottom = 2
	_room_shell.add_child(top_blue)

	var col := _column(frame, 12)

	# Room header
	var head := _row(col, 10)
	head.alignment = BoxContainer.ALIGNMENT_CENTER
	var tbox := _column(head, 1)
	tbox.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_label(tbox, "联机准备房间", 20, PAPER, _bold)
	_room_meta_lbl = _label(tbox, "PORT 19826  ·  等待成员加入", 12, MUTED, _mono)
	var leave := _button(head, "离开房间", "close", "", 34)
	leave.size_flags_horizontal = Control.SIZE_SHRINK_END
	leave.custom_minimum_size.x = 104
	leave.pressed.connect(host._on_leave_lan_room)

	_divider(col)

	# Two-column Red vs Blue vehicle seats
	var teams_row := _row(col, 14)
	for side in [["red", "红方阵营  RED", TEAM_RED], ["blue", "蓝方阵营  BLUE", TEAM_BLUE]]:
		var team_key: String = side[0]
		var team_title: String = side[1]
		var accent: Color = side[2]
		var box := PanelContainer.new()
		box.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		box.add_theme_stylebox_override("panel", _accent_box(INNER_BG, LINE, accent, "top", 2, 12, 10))
		teams_row.add_child(box)
		var tcol := _column(box, 8)
		_label(tcol, team_title, 13, accent.lightened(0.22), _bold)
		for role in Portraits.ROLES:
			var key := "%s:%s" % [team_key, role]
			var num: int = Portraits.NUMBERS[role]
			var name_txt := str(GameConfig.ARCHETYPES[role].label).get_slice(" ", 0).trim_prefix("%d号" % num)
			var sbtn := Button.new()
			sbtn.custom_minimum_size.y = 52
			sbtn.size_flags_horizontal = Control.SIZE_EXPAND_FILL
			sbtn.mouse_default_cursor_shape = Control.CURSOR_POINTING_HAND
			sbtn.add_theme_stylebox_override("normal", _box(SURFACE, LINE, 2, 10, 6))
			sbtn.add_theme_stylebox_override("hover", _box(SURFACE_HI, accent, 2, 10, 6))
			sbtn.add_theme_stylebox_override("pressed", _box(SURFACE_HI, accent, 2, 10, 6))
			sbtn.pressed.connect(func() -> void: NetworkManager.request_select_seat(team_key, role))
			tcol.add_child(sbtn)

			var srow := _row(sbtn, 10)
			srow.mouse_filter = Control.MOUSE_FILTER_IGNORE
			srow.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
			srow.offset_left = 10
			srow.offset_right = -10
			var tex := TextureRect.new()
			tex.texture = Portraits.portrait(team_key, role)
			tex.expand_mode = TextureRect.EXPAND_FIT_WIDTH_PROPORTIONAL
			tex.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
			tex.custom_minimum_size = Vector2(44, 38)
			tex.mouse_filter = Control.MOUSE_FILTER_IGNORE
			srow.add_child(tex)
			var ucol := _column(srow, 1)
			ucol.mouse_filter = Control.MOUSE_FILTER_IGNORE
			ucol.size_flags_horizontal = Control.SIZE_EXPAND_FILL
			ucol.alignment = BoxContainer.ALIGNMENT_CENTER
			var nl := _label(ucol, "%d号  %s" % [num, name_txt], 14, PAPER, _bold)
			nl.mouse_filter = Control.MOUSE_FILTER_IGNORE
			var tag := _label(ucol, "点击入座  ·  空位 AI 托管", 11, DIM)
			tag.mouse_filter = Control.MOUSE_FILTER_IGNORE
			_room_seat_btns[key] = sbtn
			_room_seat_tags[key] = tag

	# Official Referee & Spectator strip
	var spec_row := _row(col, 14)
	_room_ref_btn = Button.new()
	_room_ref_btn.custom_minimum_size.y = 54
	_room_ref_btn.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_room_ref_btn.mouse_default_cursor_shape = Control.CURSOR_POINTING_HAND
	_room_ref_btn.add_theme_stylebox_override("normal", _accent_box(INNER_BG, LINE, GOLD, "left", 3, 12, 6))
	_room_ref_btn.add_theme_stylebox_override("hover", _accent_box(SURFACE, GOLD, GOLD, "left", 3, 12, 6))
	_room_ref_btn.pressed.connect(func() -> void: NetworkManager.request_select_seat("referee", "referee"))
	spec_row.add_child(_room_ref_btn)
	var ref_in := _column(_room_ref_btn, 2)
	ref_in.mouse_filter = Control.MOUSE_FILTER_IGNORE
	ref_in.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	ref_in.offset_left = 14
	ref_in.offset_right = -12
	ref_in.alignment = BoxContainer.ALIGNMENT_CENTER
	var rl1 := _label(ref_in, "裁判方  REFEREE   (第三视角 + 飞镖/雷达控制)", 13, GOLD, _bold)
	rl1.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_room_ref_lbl = _label(ref_in, "点击担任裁判", 11, MUTED)
	_room_ref_lbl.mouse_filter = Control.MOUSE_FILTER_IGNORE

	_room_ob_btn = Button.new()
	_room_ob_btn.custom_minimum_size.y = 54
	_room_ob_btn.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_room_ob_btn.mouse_default_cursor_shape = Control.CURSOR_POINTING_HAND
	_room_ob_btn.add_theme_stylebox_override("normal", _accent_box(INNER_BG, LINE, ICE, "left", 3, 12, 6))
	_room_ob_btn.add_theme_stylebox_override("hover", _accent_box(SURFACE, ICE, ICE, "left", 3, 12, 6))
	_room_ob_btn.pressed.connect(func() -> void: NetworkManager.request_select_seat("ob", "ob"))
	spec_row.add_child(_room_ob_btn)
	var ob_in := _column(_room_ob_btn, 2)
	ob_in.mouse_filter = Control.MOUSE_FILTER_IGNORE
	ob_in.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	ob_in.offset_left = 14
	ob_in.offset_right = -12
	ob_in.alignment = BoxContainer.ALIGNMENT_CENTER
	var ol1 := _label(ob_in, "自由观战  SPECTATOR", 13, ICE, _bold)
	ol1.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_room_ob_lbl = _label(ob_in, "点击加入观战", 11, MUTED)
	_room_ob_lbl.mouse_filter = Control.MOUSE_FILTER_IGNORE

	# Match rules bar (Host configurable, Client live view)
	var cfg_panel := PanelContainer.new()
	cfg_panel.add_theme_stylebox_override("panel", _box(INNER_BG, LINE, 2, 12, 8))
	col.add_child(cfg_panel)
	var cfg_row := _row(cfg_panel, 10)
	cfg_row.alignment = BoxContainer.ALIGNMENT_CENTER
	_label(cfg_row, "飞镖:", 12, MUTED, _bold)
	for m in [["裁判手动", "referee"], ["自动", "auto"], ["关闭", "off"]]:
		var b := _button(cfg_row, m[0], "", "", 26)
		b.size_flags_horizontal = Control.SIZE_SHRINK_BEGIN
		b.custom_minimum_size.x = 64 if m[1] == "referee" else 44
		b.add_theme_font_size_override("font_size", 12)
		b.pressed.connect(func() -> void: NetworkManager.request_update_room_config({"dart_mode": m[1]}))
		_room_dart_btns[m[1]] = b

	var sep1 := ColorRect.new()
	sep1.color = LINE
	sep1.custom_minimum_size = Vector2(1, 18)
	cfg_row.add_child(sep1)

	_label(cfg_row, "雷达易伤:", 12, MUTED, _bold)
	for m in [["裁判手动", "referee"], ["自动", "auto"], ["关闭", "off"]]:
		var b := _button(cfg_row, m[0], "", "", 26)
		b.size_flags_horizontal = Control.SIZE_SHRINK_BEGIN
		b.custom_minimum_size.x = 64 if m[1] == "referee" else 44
		b.add_theme_font_size_override("font_size", 12)
		b.pressed.connect(func() -> void: NetworkManager.request_update_room_config({"radar_mode": m[1]}))
		_room_radar_btns[m[1]] = b

	var cfg_sp := Control.new()
	cfg_sp.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	cfg_row.add_child(cfg_sp)

	_room_fill_ai = _check(cfg_row, "空位 AI 补齐")
	_room_fill_ai.size_flags_horizontal = Control.SIZE_SHRINK_END
	_room_fill_ai.custom_minimum_size.y = 26
	_room_fill_ai.add_theme_font_size_override("font_size", 12)
	_room_fill_ai.toggled.connect(func(v: bool) -> void:
		if NetworkManager.is_host():
			NetworkManager.request_update_room_config({"fill_ai": v})
	)

	# Room footer
	var foot := _row(col, 10)
	foot.alignment = BoxContainer.ALIGNMENT_CENTER
	_room_self_lbl = _label(foot, "当前席位: —", 13, PAPER, _bold)
	_room_self_lbl.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_room_wait_lbl = _label(foot, "等待房主开始比赛...", 13, ICE)
	_room_wait_lbl.visible = false
	_room_start_btn = _button(foot, "开始比赛", "arrow", "primary", 42)
	_room_start_btn.size_flags_horizontal = Control.SIZE_SHRINK_END
	_room_start_btn.custom_minimum_size.x = 168
	_room_start_btn.icon_alignment = HORIZONTAL_ALIGNMENT_RIGHT
	_room_start_btn.pressed.connect(host._on_start_room_match)

func show_room(enabled: bool) -> void:
	if is_instance_valid(_console_shell):
		_console_shell.visible = not enabled
	if is_instance_valid(_room_shell):
		_room_shell.visible = enabled

func update_room_state(members: Dictionary, cfg: Dictionary, is_host: bool, my_peer: int) -> void:
	if not is_instance_valid(_room_shell):
		return
	var host_tag := "房主视角 (可配置规则并开局)" if is_host else "已连接房主 (点击席位即可换车/当裁判)"
	_room_meta_lbl.text = "PORT %d  ·  在线 %d 人  ·  %s" % [NetworkManager.DEFAULT_PORT, members.size(), host_tag]

	var fill_ai: bool = bool(cfg.get("fill_ai", true))
	var refs: Array[String] = []
	var obs: Array[String] = []
	var seat_owner := {}
	for pid in members:
		var m: Dictionary = members[pid]
		var pname: String = str(m.get("name", "玩家"))
		if int(pid) == my_peer:
			pname += " (你)"
		var role: String = str(m.get("role", "ob"))
		var team: String = str(m.get("team", "ob"))
		if role == "referee":
			refs.append(pname)
		elif role == "ob":
			obs.append(pname)
		else:
			seat_owner["%s:%s" % [team, role]] = {"pid": int(pid), "name": pname}

	for key in _room_seat_btns:
		var btn: Button = _room_seat_btns[key]
		var tag: Label = _room_seat_tags[key]
		var is_red := str(key).begins_with("red:")
		var accent := TEAM_RED if is_red else TEAM_BLUE
		if seat_owner.has(key):
			var info: Dictionary = seat_owner[key]
			var mine: bool = int(info["pid"]) == my_peer
			tag.text = str(info["name"])
			tag.add_theme_color_override("font_color", ENABLED if mine else PAPER)
			var bg := Color("251719") if (mine and is_red) else (Color("152330") if mine else Color("1d2227"))
			btn.add_theme_stylebox_override("normal", _accent_box(bg, accent if mine else LINE_HI, accent, "left", 3 if mine else 2, 10, 6))
		else:
			tag.text = "点击入座  ·  " + ("AI 托管" if fill_ai else "空位")
			tag.add_theme_color_override("font_color", DIM)
			btn.add_theme_stylebox_override("normal", _box(SURFACE, LINE, 2, 10, 6))

	var my_m: Dictionary = members.get(my_peer, {})
	var my_role: String = str(my_m.get("role", "ob"))
	var my_team: String = str(my_m.get("team", "ob"))
	_room_ref_lbl.text = (", ".join(refs)) if not refs.is_empty() else "暂无裁判 · 点击担任"
	_room_ob_lbl.text = (", ".join(obs)) if not obs.is_empty() else "暂无观战 · 点击加入"
	_room_ref_btn.add_theme_stylebox_override("normal", _accent_box(Color("292313") if my_role == "referee" else INNER_BG, GOLD if my_role == "referee" else LINE, GOLD, "left", 3, 12, 6))
	_room_ob_btn.add_theme_stylebox_override("normal", _accent_box(Color("16262b") if my_role == "ob" else INNER_BG, ICE if my_role == "ob" else LINE, ICE, "left", 3, 12, 6))

	var seat_desc := "自由观战"
	if my_role == "referee":
		seat_desc = "裁判方 (第三视角 + 飞镖/雷达控制)"
	elif my_role in Portraits.ROLES:
		var t_str := "红方" if my_team == "red" else "蓝方"
		var n_id: int = Portraits.NUMBERS[my_role]
		var r_str := str(GameConfig.ARCHETYPES[my_role].label).get_slice(" ", 0)
		seat_desc = "%s  %s (#%d)" % [t_str, r_str, n_id]
	_room_self_lbl.text = "当前席位: " + seat_desc

	var d_mode := str(cfg.get("dart_mode", "referee"))
	var r_mode := str(cfg.get("radar_mode", "referee"))
	for k in _room_dart_btns:
		var b: Button = _room_dart_btns[k]
		b.disabled = not is_host
		var active: bool = k == d_mode
		b.add_theme_stylebox_override("normal", _box(CLIENT_OK if active else SURFACE, ICE if active else LINE, 2, 6))
		b.add_theme_stylebox_override("disabled", _box(CLIENT_OK if active else INNER_BG, ICE if active else LINE, 2, 6))
	for k in _room_radar_btns:
		var b: Button = _room_radar_btns[k]
		b.disabled = not is_host
		var active: bool = k == r_mode
		b.add_theme_stylebox_override("normal", _box(CLIENT_OK if active else SURFACE, ICE if active else LINE, 2, 6))
		b.add_theme_stylebox_override("disabled", _box(CLIENT_OK if active else INNER_BG, ICE if active else LINE, 2, 6))
	_room_fill_ai.set_pressed_no_signal(fill_ai)
	_room_fill_ai.disabled = not is_host

	_room_start_btn.visible = is_host
	_room_wait_lbl.visible = not is_host

func selected_seat_index() -> int:
	return _seats.find(_group.get_pressed_button())

func selected_role() -> String:
	if is_instance_valid(referee_tab) and referee_tab.button_pressed:
		return "referee"
	if observer_tab.button_pressed:
		return "ob"
	return Portraits.ROLES[selected_seat_index()]

func _refresh_spec_line() -> void:
	if not is_instance_valid(_spec_lbl):
		return
	var idx := selected_seat_index()
	if idx >= 0 and idx < Portraits.ROLES.size():
		var role: String = Portraits.ROLES[idx]
		_spec_lbl.text = str(ROLE_SPECS.get(role, ""))

func _team_color(index: int, host: Node) -> void:
	_team_index = index
	_apply_faction_theme(host)

func _apply_faction_theme(host: Node) -> void:
	var team := "red" if _team_index == 0 else "blue"
	var accent := TEAM_RED if _team_index == 0 else TEAM_BLUE
	var tint_bg := Color("241718") if _team_index == 0 else Color("16212b")
	var opt_fg := Color("ff8078") if _team_index == 0 else Color("70c4ff")
	if is_instance_valid(host.team_opt):
		host.team_opt.add_theme_color_override("font_color", opt_fg)
		host.team_opt.add_theme_color_override("font_hover_color", PAPER)
		host.team_opt.add_theme_color_override("font_pressed_color", PAPER)
		host.team_opt.add_theme_stylebox_override("normal", _accent_box(SURFACE, LINE, accent, "left", 3, 10))
		host.team_opt.add_theme_stylebox_override("hover", _accent_box(SURFACE_HI, LINE_HI, accent, "left", 3, 10))
		host.team_opt.add_theme_stylebox_override("pressed", _accent_box(tint_bg, accent, accent, "left", 3, 10))
	for i in _seats.size():
		var btn := _seats[i]
		btn.icon = Portraits.portrait(team, Portraits.ROLES[i])
		var normal_box := _box(INNER_BG, LINE, 2, 6, 8)
		var hover_box := _box(SURFACE, LINE_HI, 2, 6, 8)
		var pressed_box := _accent_box(tint_bg, Color(accent, 0.72), accent, "top", 3, 6, 8)
		var hp_box := _accent_box(tint_bg.lightened(0.05), accent, accent, "top", 3, 6, 8)
		btn.add_theme_stylebox_override("normal", normal_box)
		btn.add_theme_stylebox_override("hover", hover_box)
		btn.add_theme_stylebox_override("pressed", pressed_box)
		btn.add_theme_stylebox_override("hover_pressed", hp_box)
		btn.add_theme_color_override("font_color", MUTED)
		btn.add_theme_color_override("font_hover_color", PAPER)
		btn.add_theme_color_override("font_pressed_color", PAPER)
		btn.add_theme_color_override("font_hover_pressed_color", PAPER)
		for state in ["normal", "hover", "pressed", "hover_pressed"]:
			btn.add_theme_color_override("icon_" + state + "_color", Color.WHITE)
	_style_launch_button(_start_btn, accent)
	_style_launch_button(_join_btn, accent)
	if is_instance_valid(_console_top_bar):
		_console_top_bar.color = _active_accent()

func _create_roles(parent: Control) -> void:
	var row := _row(parent, 8)
	for role in Portraits.ROLES:
		var number: int = Portraits.NUMBERS[role]
		var title := str(GameConfig.ARCHETYPES[role].label).get_slice(" ", 0).trim_prefix("%d号" % number)
		var btn := _button(row, "%d  %s" % [number, title], "", "", 122)
		btn.texture_filter = CanvasItem.TEXTURE_FILTER_LINEAR_WITH_MIPMAPS
		btn.expand_icon = true
		btn.add_theme_constant_override("icon_max_width", 86 if role == "tunnel_sentry" else 74)
		btn.vertical_icon_alignment = VERTICAL_ALIGNMENT_TOP
		btn.icon_alignment = HORIZONTAL_ALIGNMENT_CENTER
		btn.add_theme_font_override("font", _bold)
		btn.add_theme_font_size_override("font_size", 14)
		btn.button_group = _group
		btn.toggle_mode = true
		btn.button_pressed = _seats.is_empty()
		btn.toggled.connect(func(pressed: bool) -> void:
			if pressed:
				_refresh_spec_line()
		)
		_seats.append(btn)

func _header(host: Node) -> void:
	var bar := PanelContainer.new()
	var bar_style := _box(BAR_BG, Color.TRANSPARENT, 0, 28, 0)
	bar_style.border_width_bottom = 1
	bar_style.border_color = LINE
	bar.add_theme_stylebox_override("panel", bar_style)
	bar.anchor_left = 0.0
	bar.anchor_right = 1.0
	bar.anchor_top = 0.0
	bar.anchor_bottom = 0.0
	bar.offset_top = 0
	bar.offset_bottom = 54
	_root.add_child(bar)

	var hbox := _row(bar, 12)
	hbox.alignment = BoxContainer.ALIGNMENT_CENTER

	var mark := Control.new()
	mark.custom_minimum_size = Vector2(26, 26)
	mark.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	hbox.add_child(mark)
	mark.draw.connect(func() -> void:
		mark.draw_colored_polygon(PackedVector2Array([Vector2(1, 22), Vector2(7, 4), Vector2(13, 4), Vector2(7, 22)]), TEAM_RED)
		mark.draw_colored_polygon(PackedVector2Array([Vector2(12, 22), Vector2(18, 4), Vector2(24, 4), Vector2(18, 22)]), TEAM_BLUE)
	)

	_label(hbox, "ROBOMASTER", 18, PAPER, _display)
	_label(hbox, "RMUC 2027", 18, MUTED, _display)
	var sep := ColorRect.new()
	sep.color = LINE_HI
	sep.custom_minimum_size = Vector2(1, 16)
	sep.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	hbox.add_child(sep)
	_label(hbox, "选手端对抗模拟器", 13, MUTED).size_flags_horizontal = Control.SIZE_EXPAND_FILL

	var settings := _button(hbox, "设置  F2", "settings", "", 32)
	settings.size_flags_horizontal = Control.SIZE_SHRINK_END
	settings.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	settings.custom_minimum_size.x = 104
	settings.add_theme_font_size_override("font_size", 13)
	settings.pressed.connect(host._open_settings)

	var fs := _button(hbox, "全屏  F11", "full", "", 32)
	fs.size_flags_horizontal = Control.SIZE_SHRINK_END
	fs.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	fs.custom_minimum_size.x = 110
	fs.add_theme_font_size_override("font_size", 13)
	fs.pressed.connect(AppSettings.toggle_fullscreen)

func _background() -> void:
	var fade := ColorRect.new()
	var shader := Shader.new()
	shader.code = """
	shader_type canvas_item;
	uniform float canvas_width;
	void fragment() {
		vec3 ink = vec3(0.047, 0.055, 0.063);
		float left = 1.0 - smoothstep(420.0, 620.0, UV.x * canvas_width);
		float edge = 1.0 - smoothstep(0.0, 0.14, min(UV.y, 1.0 - UV.y));
		COLOR = vec4(ink, max(0.84 * left, 0.50 * edge));
	}"""
	var material := ShaderMaterial.new()
	material.shader = shader
	material.set_shader_parameter("canvas_width", _root.size.x)
	_root.resized.connect(func() -> void: material.set_shader_parameter("canvas_width", _root.size.x))
	fade.material = material
	fade.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_root.add_child(fade)
	fade.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)

func _field_footer(host: Node) -> void:
	var bar := PanelContainer.new()
	var bar_style := _box(BAR_BG, Color.TRANSPARENT, 0, 28, 0)
	bar_style.border_width_top = 1
	bar_style.border_color = LINE
	bar.add_theme_stylebox_override("panel", bar_style)
	bar.anchor_left = 0.0
	bar.anchor_right = 1.0
	bar.anchor_top = 1.0
	bar.anchor_bottom = 1.0
	bar.offset_top = -48
	bar.offset_bottom = 0
	_root.add_child(bar)

	var hbox := _row(bar, 12)
	hbox.alignment = BoxContainer.ALIGNMENT_CENTER

	var led := ColorRect.new()
	led.color = ENABLED
	led.custom_minimum_size = Vector2(6, 6)
	led.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	hbox.add_child(led)

	host.status_lbl = _label(hbox, "", 13, MUTED)
	host.status_lbl.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	host.status_lbl.clip_text = true

	_label(hbox, "RMUC 2027 比赛场地", 13, PAPER, _bold)
	_label(hbox, "28 × 15 m", 13, MUTED, _mono)

	var sep := ColorRect.new()
	sep.color = LINE_HI
	sep.custom_minimum_size = Vector2(1, 15)
	sep.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	hbox.add_child(sep)

	var cam_wrap := PanelContainer.new()
	cam_wrap.add_theme_stylebox_override("panel", _box(INNER_BG, LINE, 2, 2, 2))
	cam_wrap.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	hbox.add_child(cam_wrap)
	var angles := _row(cam_wrap, 2)
	var views := ButtonGroup.new()
	var iso := _tab(angles, views, "立体", "cube", "seg", 26)
	iso.custom_minimum_size.x = 80
	iso.size_flags_horizontal = Control.SIZE_SHRINK_END
	iso.button_pressed = true
	plan_button = _tab(angles, views, "俯视", "plan", "seg", 26)
	plan_button.custom_minimum_size.x = 80
	plan_button.size_flags_horizontal = Control.SIZE_SHRINK_END
	plan_button.toggled.connect(func(enabled: bool) -> void:
		if _view_tween and _view_tween.is_valid():
			_view_tween.kill()
		_view_tween = _root.create_tween().set_trans(Tween.TRANS_CUBIC).set_ease(Tween.EASE_IN_OUT)
		_view_tween.tween_method(_set_angle, _plan_weight, float(enabled), 0.42)
	)

func _set_angle(weight: float) -> void:
	_plan_weight = weight
	_frame_preview()

func _frame_preview() -> void:
	if _root.size.y <= 0:
		return
	var yaw := deg_to_rad(lerpf(24, 0, _plan_weight))
	var pitch := deg_to_rad(lerpf(42, 90, _plan_weight))
	var axis := Basis.from_euler(Vector3(-pitch, yaw, 0))
	var w := 28.8 * absf(axis.x.x) + 15.8 * absf(axis.x.z)
	var h := 28.8 * absf(axis.y.x) + 15.8 * absf(axis.y.z)
	var area := _root.size - Vector2(536, 210)
	var meters_per_px := maxf(w / maxf(area.x, 1.0), h / maxf(area.y, 1.0))
	preview.size = meters_per_px * _root.size.y
	var offset := Vector2(224, -4)
	preview.transform = Transform3D(axis, Vector3(14, 0.4, 7.5) + axis.z * 21.0 + (axis.y * offset.y - axis.x * offset.x) * meters_per_px)

func build_settings(host: Node) -> void:
	host.settings_layer = CanvasLayer.new()
	host.settings_layer.name = "SettingsUI"
	host.settings_layer.layer = 10
	host.settings_layer.visible = false
	host.add_child(host.settings_layer)
	var shade := ColorRect.new()
	shade.theme = _root.theme
	shade.color = Color("050608cc")
	host.settings_layer.add_child(shade)
	shade.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)

	var shell := Control.new()
	shell.anchor_left = 0.5
	shell.anchor_right = 0.5
	shell.anchor_top = 0.5
	shell.anchor_bottom = 0.5
	shell.offset_left = -336
	shell.offset_right = 336
	shell.offset_top = -318
	shell.offset_bottom = 318
	shade.add_child(shell)

	var panel := PanelContainer.new()
	var style := _box(Color("191c1ff7"), LINE_HI, 2, 28, 22)
	style.shadow_color = Color(0, 0, 0, 0.58)
	style.shadow_size = 18
	panel.add_theme_stylebox_override("panel", style)
	panel.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	shell.add_child(panel)

	var top_bar := ColorRect.new()
	top_bar.color = CLIENT_OK_EDGE
	top_bar.mouse_filter = Control.MOUSE_FILTER_IGNORE
	top_bar.anchor_left = 0.0
	top_bar.anchor_right = 1.0
	top_bar.anchor_top = 0.0
	top_bar.anchor_bottom = 0.0
	top_bar.offset_top = 0
	top_bar.offset_bottom = 2
	shell.add_child(top_bar)

	var col := _column(panel, 11)
	var header := _row(col, 10)
	header.alignment = BoxContainer.ALIGNMENT_CENTER
	var title_box := _column(header, 1)
	title_box.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_label(title_box, "系统设置", 20, PAPER, _bold)
	_label(title_box, "CLIENT CONFIGURATION", 11, DIM, _mono)
	var close := _button(header, "", "close", "subtle", 32)
	close.size_flags_horizontal = Control.SIZE_SHRINK_END
	close.custom_minimum_size.x = 32
	close.icon_alignment = HORIZONTAL_ALIGNMENT_CENTER
	close.pressed.connect(host._close_settings)

	_divider(col)
	_label(col, "显示与对局规则", 13, PAPER, _bold)
	var display := _row(col, 12)
	host.chk_fpv = _check(display, "默认第一人称")
	host.chk_fullscreen = _check(display, "全屏显示 (Esc退出)")
	host.chk_leg_sounds = _check(display, "轮腿机械音效")
	host.chk_auto_darts = _check(col, "单人自动虚拟飞镖 (关闭可防随机飞镖秒杀前哨)")
	host.lbl_sens = _label(col, "", 13, MUTED)
	host.slider_sens = _slider(col, 0.001, 0.008, 0.0002)
	host.slider_sens.value_changed.connect(func(v: float) -> void:
		host.lbl_sens.text = "鼠标灵敏度    %.4f" % v
	)

	_space(col, 2)
	_divider(col)
	_label(col, "算法与外部桥接", 13, PAPER, _bold)
	var modules := _row(col, 12)
	host.chk_rl = _check(modules, "RL 协同决策  v15.1")
	host.chk_aim = _check(modules, "外置视觉自瞄")
	host.lbl_hit_rate = _label(col, "", 13, MUTED)
	host.slider_hit_rate = _slider(col, 0.20, 0.85, 0.01)
	host.slider_hit_rate.value_changed.connect(func(v: float) -> void:
		host.lbl_hit_rate.text = "哨兵模拟命中率    %d%%" % roundi(v * 100.0)
	)
	_label(col, "自瞄桥接脚本路径", 13, MUTED)
	host.edit_aim_script = _input_field(col)
	host.edit_aim_script.add_theme_font_size_override("font_size", 13)

	var flex := Control.new()
	flex.size_flags_vertical = Control.SIZE_EXPAND_FILL
	col.add_child(flex)

	_divider(col)
	var buttons := _row(col, 8)
	_back = _button(buttons, "返回大厅", "", "subtle", 38)
	_back.size_flags_horizontal = Control.SIZE_SHRINK_BEGIN
	_back.custom_minimum_size.x = 86
	_back.pressed.connect(host._return_to_lobby)
	_back_room = _button(buttons, "返回房间", "", "", 38)
	_back_room.size_flags_horizontal = Control.SIZE_SHRINK_BEGIN
	_back_room.custom_minimum_size.x = 96
	_back_room.visible = false
	_back_room.pressed.connect(host._on_return_to_room)
	_rematch = _button(buttons, "重新开局 (F5)", "", "", 38)
	_rematch.size_flags_horizontal = Control.SIZE_SHRINK_BEGIN
	_rematch.custom_minimum_size.x = 118
	_rematch.pressed.connect(host._restart_current_match)
	var spacer := Control.new()
	spacer.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	buttons.add_child(spacer)
	var cancel := _button(buttons, "取消", "", "", 38)
	cancel.size_flags_horizontal = Control.SIZE_SHRINK_END
	cancel.custom_minimum_size.x = 76
	cancel.pressed.connect(host._close_settings)
	var apply := _button(buttons, "保存并应用", "", "primary", 38)
	apply.size_flags_horizontal = Control.SIZE_SHRINK_END
	apply.custom_minimum_size.x = 122
	apply.pressed.connect(host._apply_and_close_settings)

	host.settings_layer.visibility_changed.connect(func() -> void:
		var in_match: bool = not bool(host.lobby_layer.visible)
		_back.visible = in_match
		_back_room.visible = in_match and NetworkManager.is_lan_active and NetworkManager.is_host()
		_rematch.visible = in_match and not NetworkManager.is_lan_active
		_root.visible = not bool(host.settings_layer.visible)
	)

func _check(parent: Node, txt: String) -> CheckBox:
	var check := CheckBox.new()
	check.text = txt
	check.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	check.mouse_default_cursor_shape = Control.CURSOR_POINTING_HAND
	check.custom_minimum_size.y = 32
	check.add_theme_constant_override("h_separation", 9)
	check.add_theme_font_size_override("font_size", 14)
	check.add_theme_color_override("font_color", PAPER)
	check.add_theme_color_override("font_hover_color", PAPER)
	check.add_theme_color_override("font_pressed_color", PAPER)
	check.add_theme_icon_override("checked", _icon("M3 3h18v18H3z M7 12l3 3 7-7", 18))
	check.add_theme_icon_override("unchecked", _icon("M3 3h18v18H3z", 18))
	check.add_theme_color_override("icon_pressed_color", ICE)
	check.add_theme_color_override("icon_normal_color", DIM)
	check.add_theme_color_override("icon_hover_color", MUTED)
	parent.add_child(check)
	return check

func _slider(parent: Node, low: float, high: float, step: float) -> HSlider:
	var slider := HSlider.new()
	slider.min_value = low
	slider.max_value = high
	slider.step = step
	slider.custom_minimum_size.y = 20
	var track := _box(LINE, Color.TRANSPARENT, 1)
	track.content_margin_top = 4
	slider.add_theme_stylebox_override("slider", track)
	for state in ["grabber_area", "grabber_area_highlight"]:
		slider.add_theme_stylebox_override(state, _box(CLIENT_OK_EDGE, Color.TRANSPARENT, 1))
	parent.add_child(slider)
	return slider
