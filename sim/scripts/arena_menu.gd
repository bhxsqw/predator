extends RefCounted
## Lobby and settings presentation. The game controller owns all match callbacks.

const INK := Color("09111a")
const PAPER := Color("f5f8fb")
const MUTED := Color("9cb3c7")
const LINE := Color("33485c")
const MINT := Color("4ef2c8")
const SURFACE := Color("13202e")
const Portraits = preload("res://scripts/robot_portraits.gd")
const ICONS := {
	"pilot": "M12 2v5m0 10v5M2 12h5m10 0h5M20 12a8 8 0 1 1-16 0 8 8 0 1 1 16 0M11 12h2",
	"watch": "M2 12Q12-2 22 12 12 26 2 12z M15.5 12a3.5 3.5 0 1 1-7 0 3.5 3.5 0 1 1 7 0",
	"screen": "M3 4h18v13H3z M12 17v3 M8 20h8",
	"lan": "M9 3h6v5H9z M12 8v4 M5 16v-4h14v4 M2 16h6v5H2z M16 16h6v5h-6z",
	"full": "M4 9V4h5 M15 4h5v5 M20 15v5h-5 M9 20H4v-5",
	"settings": "M3 6h4 M11 6h10 M3 12h10 M17 12h4 M3 18h5 M12 18h9 M11 6a2 2 0 1 1-4 0 2 2 0 1 1 4 0 M17 12a2 2 0 1 1-4 0 2 2 0 1 1 4 0 M12 18a2 2 0 1 1-4 0 2 2 0 1 1 4 0",
	"arrow": "M3 12h17 M13 5l7 7-7 7",
	"check": "M4 12l5 5L20 6",
	"cube": "M3 7l9-5 9 5v10l-9 5-9-5z M3 7l9 5 9-5 M12 12v10",
	"plan": "M3 5h18v14H3z M12 5v14 M3 9h4v6H3 M21 9h-4v6h4",
	"close": "M5 5l14 14 M19 5L5 19",
}
var operator_tab: Button
var observer_tab: Button
var lan_tab: Button
var plan_button: Button
var preview: Camera3D
var _root: Control
var _local: VBoxContainer
var _network: VBoxContainer
var _seats: Array[Button] = []
var _back: Button
var _rematch: Button
var _group := ButtonGroup.new()
var _icons := {}
var _regular := SystemFont.new()
var _bold := SystemFont.new()
var _display := SystemFont.new()
var _mono := SystemFont.new()
var _view_tween: Tween
var _plan_weight := 0.0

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
	_display.font_names = PackedStringArray(["Bahnschrift", "Segoe UI", "Lato", "Arial"])
	_display.font_weight = 900
	_display.font_italic = true
	_display.subpixel_positioning = TextServer.SUBPIXEL_POSITIONING_AUTO
	_mono.font_names = PackedStringArray(["Consolas", "JetBrains Mono", "DejaVu Sans Mono"])
	_mono.font_weight = 600
	_mono.subpixel_positioning = TextServer.SUBPIXEL_POSITIONING_AUTO

func _icon(path: String, px := 20) -> Texture2D:
	var key := path + str(px)
	if not _icons.has(key):
		var source := '<svg xmlns="http://www.w3.org/2000/svg" width="%d" height="%d" viewBox="0 0 24 24"><path fill="none" stroke="white" stroke-linecap="round" stroke-linejoin="round" stroke-width="1.7" d="%s"/></svg>' % [px, px, ICONS.get(path, path)]
		var image := Image.new()
		image.load_svg_from_string(source)
		_icons[key] = ImageTexture.create_from_image(image)
	return _icons[key]

func _box(bg: Color, border := Color.TRANSPARENT, radius := 7, pad := 0) -> StyleBoxFlat:
	var s := StyleBoxFlat.new()
	s.bg_color = bg
	s.set_corner_radius_all(radius)
	s.border_color = border
	s.set_border_width_all(1 if border.a else 0)
	s.content_margin_left = pad
	s.content_margin_right = pad
	return s

func _place(parent: Node, item: Control, x: float, y: float, w: float, h: float) -> void:
	parent.add_child(item)
	item.position = Vector2(x, y)
	item.size = Vector2(w, h)

func _dock(item: Control, anchor: Vector2, offset: Vector2) -> void:
	item.anchor_left = anchor.x
	item.anchor_right = anchor.x
	item.anchor_top = anchor.y
	item.anchor_bottom = anchor.y
	item.position = item.get_parent_area_size() * anchor + offset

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

func _row(parent: Node, gap := 10) -> HBoxContainer:
	var row := HBoxContainer.new()
	row.add_theme_constant_override("separation", gap)
	parent.add_child(row)
	return row

func _column(parent: Node, gap := 12) -> VBoxContainer:
	var col := VBoxContainer.new()
	col.add_theme_constant_override("separation", gap)
	parent.add_child(col)
	return col

func _space(parent: Node, height: int) -> void:
	var gap := Control.new()
	gap.custom_minimum_size.y = height
	parent.add_child(gap)

func _style_button(btn: Button, mode: String) -> void:
	var primary := mode == "primary"
	var quiet := mode == "subtle"
	var tab := mode == "tab"
	var base := MINT if primary else (Color.TRANSPARENT if quiet or tab else SURFACE)
	var hover := MINT.lightened(0.17) if primary else Color("253644")
	var active := MINT.darkened(0.15) if primary else Color("193d3c")
	var fg := INK if primary else (MUTED if tab else PAPER)
	var edge := Color.TRANSPARENT if primary or quiet or tab else LINE
	var pad := 4 if quiet else 12
	if tab and btn.text in ["本地练习", "局域网"]:
		pad = 7
	btn.add_theme_stylebox_override("normal", _box(base, edge, 7, pad))
	btn.add_theme_stylebox_override("hover", _box(hover, edge, 7, pad))
	btn.add_theme_stylebox_override("pressed", _box(active, MINT if not primary else active, 7, pad))
	btn.add_theme_stylebox_override("hover_pressed", _box(active.lightened(0.04), MINT, 7, pad))
	btn.add_theme_stylebox_override("focus", _box(Color.TRANSPARENT, Color(MINT, 0.8)))
	for prefix in ["font_", "icon_"]:
		btn.add_theme_color_override(prefix + "normal_color" if prefix == "icon_" else "font_color", fg)
		btn.add_theme_color_override(prefix + "hover_color", INK if primary else PAPER)
		btn.add_theme_color_override(prefix + "pressed_color", INK if primary else MINT)
		btn.add_theme_color_override(prefix + "hover_pressed_color", INK if primary else MINT)
	btn.add_theme_font_size_override("font_size", 20 if primary else 16)
	btn.add_theme_font_override("font", _bold if primary else _regular)
	btn.add_theme_constant_override("h_separation", 9)
	btn.mouse_default_cursor_shape = Control.CURSOR_POINTING_HAND

func _button(parent: Node, txt: String, icon_name := "", mode := "", height := 44) -> Button:
	var btn := Button.new()
	btn.text = txt
	btn.custom_minimum_size.y = height
	btn.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	if icon_name != "":
		btn.icon = _icon(icon_name)
	_style_button(btn, mode)
	parent.add_child(btn)
	return btn

func _tab(parent: Node, group: ButtonGroup, txt: String, icon_name: String) -> Button:
	var btn := _button(parent, txt, icon_name, "tab")
	btn.toggle_mode = true
	btn.button_group = group
	return btn

func _input_field(parent: Node) -> LineEdit:
	var line := LineEdit.new()
	line.custom_minimum_size.y = 46
	line.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	line.add_theme_stylebox_override("normal", _box(INK, LINE, 6, 14))
	line.add_theme_stylebox_override("focus", _box(Color.TRANSPARENT, MINT))
	line.add_theme_color_override("caret_color", MINT)
	line.add_theme_color_override("selection_color", Color("1d615c"))
	line.add_theme_font_override("font", _mono)
	parent.add_child(line)
	return line

func _option(parent: Node, names: Array) -> OptionButton:
	var opt := OptionButton.new()
	for item in names:
		opt.add_item(item)
	opt.custom_minimum_size.y = 46
	opt.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_style_button(opt, "")
	var popup := opt.get_popup()
	popup.add_theme_stylebox_override("panel", _box(SURFACE, LINE, 7, 10))
	popup.add_theme_constant_override("v_separation", 14)
	popup.add_theme_font_override("font", _regular)
	parent.add_child(opt)
	return opt

func _theme() -> Theme:
	var t := Theme.new()
	t.default_font = _regular
	t.default_font_size = 16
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
	_field_footer()
	var panel := _column(_root, 0)
	_dock(panel, Vector2(0, 0.5), Vector2(62, -288))
	panel.size.x = 396
	var header := _row(panel, 4)
	header.alignment = BoxContainer.ALIGNMENT_CENTER
	_label(header, "对战大厅", 36, PAPER, _bold).size_flags_horizontal = Control.SIZE_EXPAND_FILL
	var group := ButtonGroup.new()
	var local_tab := _tab(header, group, "本地练习", "screen")
	local_tab.button_pressed = true
	lan_tab = _tab(header, group, "局域网", "lan")
	for tab in [local_tab, lan_tab]:
		tab.size_flags_horizontal = Control.SIZE_SHRINK_END
		tab.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	_space(panel, 24)

	var modes := _row(panel, 10)
	var views := ButtonGroup.new()
	operator_tab = _tab(modes, views, "第一人称操作", "pilot")
	observer_tab = _tab(modes, views, "自由观战", "watch")
	operator_tab.button_pressed = true
	for tab in [operator_tab, observer_tab]:
		_style_button(tab, "")
		tab.custom_minimum_size.y = 58
		tab.add_theme_font_override("font", _bold)
		tab.add_theme_font_size_override("font_size", 18)
	_space(panel, 26)

	var roles := _column(panel, 12)
	var lineup := _row(roles)
	_label(lineup, "选择兵种", 17, MUTED).size_flags_horizontal = Control.SIZE_EXPAND_FILL
	host.team_opt = _option(lineup, ["红方", "蓝方"])
	host.team_opt.custom_minimum_size = Vector2(122, 38)
	host.team_opt.size_flags_horizontal = Control.SIZE_SHRINK_END
	host.team_opt.item_selected.connect(_team_color.bind(host))
	_create_roles(roles)
	_team_color(0, host)
	var controls := _column(panel, 12)
	controls.hide()
	_label(controls, "自由镜头", 17, MUTED)
	for action in [["移动镜头", "W A S D"], ["升高 / 降低", "E / C"], ["转动视角", "鼠标"]]:
		var row := _row(controls)
		_label(row, action[0], 17).size_flags_horizontal = Control.SIZE_EXPAND_FILL
		_label(row, action[1], 17, MINT, _bold)
	_space(panel, 24)

	_local = _column(panel, 14)
	var start := _button(_local, "进入对战", "arrow", "primary", 58)
	start.icon_alignment = HORIZONTAL_ALIGNMENT_RIGHT
	start.pressed.connect(host._on_start_singleplayer)
	var hint := _label(_local, "O 补弹　按住 Shift 小陀螺　F12 帮助", 15, MUTED)
	observer_tab.toggled.connect(func(observing: bool) -> void:
		roles.visible = not observing
		controls.visible = observing
		hint.text = "F3 接管车辆　 P 打开设置" if observing else "O 补弹　按住 Shift 小陀螺　F12 帮助"
		start.text = "开始观战" if observing else "进入对战"
		host._refresh_lobby_status()
	)
	_network = _column(panel, 12)
	_network.hide()
	_label(_network, "房主 IP 地址    /    端口 19826", 15, MUTED)
	host.ip_edit = _input_field(_network)
	host.ip_edit.text = "127.0.0.1"
	host.ip_edit.placeholder_text = "192.168.1.100"
	host.ip_edit.text_submitted.connect(func(_value: String) -> void: host._on_join_lan())
	var actions := _row(_network)
	_button(actions, "创建房间", "lan", "", 52).pressed.connect(host._on_host_lan)
	_button(actions, "加入房间", "arrow", "primary", 52).pressed.connect(host._on_join_lan)
	host.status_lbl = _label(_root, "", 15, MUTED)
	_dock(host.status_lbl, Vector2(0, 1), Vector2(62, -121))
	host.status_lbl.size = Vector2(442, 48)
	host.status_lbl.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	lan_tab.toggled.connect(func(lan: bool) -> void:
		_local.visible = not lan
		_network.visible = lan
		host._refresh_lobby_status()
	)

func selected_seat_index() -> int:
	return _seats.find(_group.get_pressed_button())

func selected_role() -> String:
	if observer_tab.button_pressed:
		return "ob"
	return Portraits.ROLES[selected_seat_index()]

func _team_color(index: int, host: Node) -> void:
	var team := "red" if index == 0 else "blue"
	host.team_opt.add_theme_color_override("font_color", Color("ff8989") if index == 0 else Color("81bbff"))
	for i in _seats.size():
		_seats[i].icon = Portraits.portrait(team, Portraits.ROLES[i])

func _create_roles(parent: Control) -> void:
	var row := _row(parent, 10)
	for role in Portraits.ROLES:
		var number: int = Portraits.NUMBERS[role]
		var title := str(GameConfig.ARCHETYPES[role].label).get_slice(" ", 0).trim_prefix("%d号" % number)
		var btn := _button(row, "%d  %s" % [number, title], "", "", 124)
		btn.texture_filter = CanvasItem.TEXTURE_FILTER_LINEAR_WITH_MIPMAPS
		btn.expand_icon = true
		btn.add_theme_constant_override("icon_max_width", 94 if role == "tunnel_sentry" else 80)
		btn.vertical_icon_alignment = VERTICAL_ALIGNMENT_TOP
		btn.icon_alignment = HORIZONTAL_ALIGNMENT_CENTER
		for state in ["normal", "hover", "pressed", "hover_pressed"]:
			btn.get_theme_stylebox(state).content_margin_top = 9
			btn.add_theme_color_override("icon_" + state + "_color", Color.WHITE)
		btn.button_group = _group
		btn.toggle_mode = true
		btn.button_pressed = _seats.is_empty()
		_seats.append(btn)

func _header(host: Node) -> void:
	var brand := _row(_root, 9)
	brand.position = Vector2(62, 41)
	var mark := Control.new()
	mark.custom_minimum_size = Vector2(43, 43)
	brand.add_child(mark)
	mark.draw.connect(func() -> void:
		for offset in [0, 15]:
			var p := Vector2(offset, 5)
			mark.draw_colored_polygon(PackedVector2Array([p + Vector2(0, 29), p + Vector2(12, 2), p + Vector2(24, 2), p + Vector2(12, 29)]), MINT)
	)
	_label(brand, "RMUC", 30, PAPER, _display)
	_label(brand, "2027", 30, MINT, _display)
	_label(brand, "    /    超级对抗赛模拟器", 16, MUTED)
	var util := _row(_root, 10)
	_dock(util, Vector2(1, 0), Vector2(-312, 43))
	var settings := _button(util, "设置   F2", "settings")
	settings.custom_minimum_size.x = 116
	settings.pressed.connect(host._open_settings)
	var fs := _button(util, "全屏   F11", "full")
	fs.custom_minimum_size.x = 126
	fs.pressed.connect(AppSettings.toggle_fullscreen)

func _background() -> void:
	var fade := ColorRect.new()
	var shader := Shader.new()
	shader.code = """
	shader_type canvas_item;
	uniform float canvas_width;
	void fragment() {
		vec3 ink = vec3(0.035, 0.055, 0.082);
		float left = 1.0 - smoothstep(394.0, 630.0, UV.x * canvas_width);
		float edge = 1.0 - smoothstep(0.0, 0.28, min(UV.y, 1.0 - UV.y));
		COLOR = vec4(ink, max(0.995 * left, 0.93 * edge));
	}"""
	var material := ShaderMaterial.new()
	material.shader = shader
	material.set_shader_parameter("canvas_width", _root.size.x)
	_root.resized.connect(func() -> void: material.set_shader_parameter("canvas_width", _root.size.x))
	fade.material = material
	fade.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_root.add_child(fade)
	fade.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	for y in [119, 752]:
		var rule := ColorRect.new()
		rule.color = LINE
		_place(_root, rule, 62, y, 1316, 1)
		if y == 752:
			_dock(rule, Vector2(0, 1), Vector2(62, -148))
		rule.anchor_right = 1.0
		rule.offset_right = -62

func _field_footer() -> void:
	var field := _column(_root, 1)
	_dock(field, Vector2(0, 1), Vector2(514, -119))
	_label(field, "RMUC 2027  比赛场地", 19, PAPER, _bold)
	_label(field, "28 × 15 m", 16, MUTED, _mono)
	var angles := _row(_root, 6)
	_dock(angles, Vector2.ONE, Vector2(-278, -117))
	var views := ButtonGroup.new()
	var iso := _tab(angles, views, "立体", "cube")
	iso.custom_minimum_size.x = 105
	iso.button_pressed = true
	plan_button = _tab(angles, views, "俯视", "plan")
	plan_button.custom_minimum_size.x = 105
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
	# Project all corners of the horizontal rectangle. Keep them inside the
	# empty part of the canvas, independent of the camera pitch.
	if _root.size.y <= 0:
		return
	var yaw := deg_to_rad(lerpf(24, 0, _plan_weight))
	var pitch := deg_to_rad(lerpf(42, 90, _plan_weight))
	var axis := Basis.from_euler(Vector3(-pitch, yaw, 0))
	var w := 28.8 * absf(axis.x.x) + 15.8 * absf(axis.x.z)
	var h := 28.8 * absf(axis.y.x) + 15.8 * absf(axis.y.z)
	var area := _root.size - Vector2(552, 332)
	var meters_per_px := maxf(w / maxf(area.x, 1.0), h / maxf(area.y, 1.0))
	preview.size = meters_per_px * _root.size.y
	var offset := Vector2(215, -9)
	# Keep the entire field within the sun's 38 m shadow range. Orthographic
	# framing depends on preview.size, so zoom and screen alignment stay fixed.
	preview.transform = Transform3D(axis, Vector3(14, 0.4, 7.5) + axis.z * 21.0 + (axis.y * offset.y - axis.x * offset.x) * meters_per_px)

func build_settings(host: Node) -> void:
	host.settings_layer = CanvasLayer.new()
	host.settings_layer.name = "SettingsUI"
	host.settings_layer.layer = 10
	host.settings_layer.visible = false
	host.add_child(host.settings_layer)
	var shade := ColorRect.new()
	shade.theme = _root.theme
	shade.color = Color("03080dce")
	host.settings_layer.add_child(shade)
	shade.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	var panel := PanelContainer.new()
	var style := _box(Color("101923"), LINE, 14, 36)
	style.content_margin_top = 30
	style.content_margin_bottom = 32
	panel.add_theme_stylebox_override("panel", style)
	_place(shade, panel, 0, 0, 680, 672)
	_dock(panel, Vector2(0.5, 0.5), -0.5 * panel.size)
	var col := _column(panel, 13)
	var header := _row(col)
	_label(header, "模拟器设置", 26, PAPER, _bold).size_flags_horizontal = Control.SIZE_EXPAND_FILL
	var close := _button(header, "", "close", "subtle", 38)
	close.size_flags_horizontal = Control.SIZE_SHRINK_END
	close.custom_minimum_size.x = 38
	close.icon_alignment = HORIZONTAL_ALIGNMENT_CENTER
	close.pressed.connect(host._close_settings)
	_space(col, 2)
	_label(col, "显示与操作", 16, MINT, _bold)
	var display := _row(col)
	host.chk_fpv = _check(display, "默认第一人称")
	host.chk_fullscreen = _check(display, "全屏显示")
	host.lbl_sens = _label(col, "", 16)
	host.slider_sens = _slider(col, 0.001, 0.008, 0.0002)
	host.slider_sens.value_changed.connect(func(v: float) -> void:
		host.lbl_sens.text = "鼠标灵敏度    %.4f" % v
	)
	_space(col, 4)
	_label(col, "算法模块", 16, MINT, _bold)
	var modules := _row(col)
	host.chk_rl = _check(modules, "RL 协同决策  v15.1")
	host.chk_aim = _check(modules, "外置视觉自瞄")
	host.lbl_hit_rate = _label(col, "", 16)
	host.slider_hit_rate = _slider(col, 0.20, 0.85, 0.01)
	host.slider_hit_rate.value_changed.connect(func(v: float) -> void:
		host.lbl_hit_rate.text = "哨兵模拟命中率    %d%%" % roundi(v * 100.0)
	)
	_label(col, "自瞄桥接脚本路径", 16)
	host.edit_aim_script = _input_field(col)
	host.edit_aim_script.add_theme_font_size_override("font_size", 14)
	var flex := Control.new()
	flex.size_flags_vertical = Control.SIZE_EXPAND_FILL
	col.add_child(flex)
	var buttons := _row(col, 12)
	_back = _button(buttons, "返回大厅", "", "subtle")
	_back.pressed.connect(host._return_to_lobby)
	_rematch = _button(buttons, "重新开局 (F5)", "", "")
	_rematch.custom_minimum_size.x = 136
	_rematch.pressed.connect(host._restart_current_match)
	var spacer := Control.new()
	spacer.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	buttons.add_child(spacer)
	_button(buttons, "取消").pressed.connect(host._close_settings)
	var apply := _button(buttons, "保存并应用", "", "primary", 48)
	apply.custom_minimum_size.x = 154
	apply.pressed.connect(host._apply_and_close_settings)
	host.settings_layer.visibility_changed.connect(func() -> void:
		var in_match: bool = not bool(host.lobby_layer.visible)
		_back.visible = in_match
		_rematch.visible = in_match and not NetworkManager.is_lan_active
		_root.visible = not bool(host.settings_layer.visible)
	)

func _check(parent: Node, txt: String) -> CheckBox:
	var check := CheckBox.new()
	check.text = txt
	check.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	check.mouse_default_cursor_shape = Control.CURSOR_POINTING_HAND
	check.custom_minimum_size.y = 38
	check.add_theme_constant_override("h_separation", 10)
	check.add_theme_icon_override("checked", _icon("M3 3h18v18H3z M7 12l3 3 7-7", 22))
	check.add_theme_icon_override("unchecked", _icon("M3 3h18v18H3z", 22))
	check.add_theme_color_override("icon_pressed_color", MINT)
	check.add_theme_color_override("icon_normal_color", MUTED)
	parent.add_child(check)
	return check

func _slider(parent: Node, low: float, high: float, step: float) -> HSlider:
	var slider := HSlider.new()
	slider.min_value = low
	slider.max_value = high
	slider.step = step
	slider.custom_minimum_size.y = 22
	var track := _box(LINE)
	track.content_margin_top = 4
	slider.add_theme_stylebox_override("slider", track)
	for state in ["grabber_area", "grabber_area_highlight"]:
		slider.add_theme_stylebox_override(state, _box(MINT))
	parent.add_child(slider)
	return slider
