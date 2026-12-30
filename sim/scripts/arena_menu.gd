extends "res://scripts/lobby_style.gd"
## The map is the live arena viewed by its own orthographic camera.
const Choice = preload("res://scripts/lobby_choice.gd")
const Room = preload("res://scripts/lobby_room.gd")
const HOME := "home"
const LOCAL := "local"
const QUICK := "quick"
const CUSTOM := "custom"
const LAN := "lan"
const ROOM := "room"
const HELP := "help"
const LOGO := '<svg xmlns="http://www.w3.org/2000/svg" width="346" height="80" viewBox="0 0 346 80"><g fill="#f0f6fa" fill-rule="evenodd" transform="matrix(1 0 -0.194 1 16 0)"><path d="M0 80V0H61L74 13V40L62 52H53L76 80H50L30 54H20V80ZM20 17V37H49L54 32V22L49 17Z"/><path transform="translate(83)" d="M0 80V0H24L46 42 68 0H92V80H72V30L51 69H41L20 30V80Z"/><path transform="translate(182)" d="M0 0H21V57L26 62H50L55 57V0H76V65L61 80H15L0 65Z"/><path transform="translate(265)" d="M74 17H27L21 23V57L27 63H74V80H15L0 65V15L15 0H74Z"/></g></svg>'
const YEAR := '<svg xmlns="http://www.w3.org/2000/svg" width="304" height="80" viewBox="0 0 304 80"><defs><linearGradient id="metal" x1="0" y1="0" x2="0" y2="1"><stop offset="0%" stop-color="#ecf7ff"/><stop offset="47%" stop-color="#badcf0"/><stop offset="100%" stop-color="#79a9cb"/></linearGradient></defs><g fill="url(#metal)" fill-rule="evenodd" transform="matrix(1 0 -0.194 1 16 0)"><path d="M0 0H54L66 12V35L54 47H18L14 51V67H66V80H0V45L11 34H47L52 29V18L47 13H0Z"/><path transform="translate(73)" d="M0 12 12 0H56L68 12V68L56 80H12L0 68ZM14 19V61L20 67H48L54 61V19L48 13H20Z"/><path transform="translate(148)" d="M0 0H54L66 12V35L54 47H18L14 51V67H66V80H0V45L11 34H47L52 29V18L47 13H0Z"/><path transform="translate(221)" d="M0 0H67V13L29 80H12L51 13H0Z"/></g></svg>'
const MARK := '<svg xmlns="http://www.w3.org/2000/svg" width="40" height="28"><path fill="#eef7fc" d="M0 28 10 0h12L12 28z"/><path fill="#a3d8f4" d="M18 28 28 0h12L30 28z"/></svg>'

var operator_tab: Button
var observer_tab: Button
var referee_tab: Button
var plan_button: Button
var preview: Camera3D
var page := HOME
var board := Room.new()
var _host: Node
var _root: Control
var _console_shell: Control
var _room_shell: Control
var _pages := {}
var _choices := {}
var _picked := {}
var _header: HBoxContainer
var _footer: HBoxContainer
var _map_bar: HBoxContainer
var _instructions: HBoxContainer
var _selector_keys: HBoxContainer
var _indicators := []
var _gear: Button
var _back: Button
var _back_room: Button
var _rematch: Button
var _join: Button
var _create: Button
var _sky: ShaderMaterial
var _angle_motion: Tween
var _slide: Tween
var _plan_weight := 0.0
var _wide := 0.0
var _connecting := false
var _previous_help := HOME

func build_lobby(host: Node) -> void:
	_host = host
	host.lobby_layer = CanvasLayer.new()
	host.lobby_layer.name = "LobbyUI"
	host.add_child(host.lobby_layer)
	_root = Control.new()
	_root.theme = _theme()
	_root.texture_filter = CanvasItem.TEXTURE_FILTER_LINEAR_WITH_MIPMAPS
	host.lobby_layer.add_child(_root)
	_root.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	_build_camera()
	_console_shell = Control.new()
	_console_shell.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_root.add_child(_console_shell)
	_console_shell.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	_build_chrome()
	_build_home()
	_build_local()
	_build_lan()
	_build_help()
	_room_shell = board.build(_root, host)
	_room_shell.name = "Room"
	_room_shell.hide()
	_root.resized.connect(_layout)
	navigate(HOME, false)
	_layout()
	_layout.call_deferred()
	refresh_status()

func _build_camera() -> void:
	preview = Camera3D.new()
	preview.name = "ArenaPreview"
	preview.cull_mask &= ~preload("res://scripts/venue.gd").ROOM_LAYER
	preview.projection = Camera3D.PROJECTION_ORTHOGONAL
	_host.add_child(preview)
	preview.make_current()
	if DisplayServer.get_name() == "headless":
		return
	# A camera-local backdrop behind the field keeps 2D layers out of the depth pass.
	var bg := MeshInstance3D.new()
	bg.name = "ArenaBackdrop"
	var quad := QuadMesh.new()
	quad.size = Vector2(2, 2)
	bg.mesh = quad
	bg.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	bg.position.z = -60.0
	_sky = ShaderMaterial.new()
	_sky.shader = preload("res://scripts/lobby_background.gdshader")
	bg.material_override = _sky
	preview.add_child(bg)
	_host.lobby_layer.visibility_changed.connect(func(): bg.visible = _host.lobby_layer.visible)

func _build_chrome() -> void:
	_header = _row(_root, 9)
	_image(_header, _art(MARK), Vector2(26,19))
	var wordmark := SystemFont.new()
	wordmark.font_names = PackedStringArray(["Arial Black", "Bahnschrift", "Arial"])
	wordmark.font_weight = 900
	_label(_header, "ROBOMASTER", 19, PAPER, _spaced(wordmark, 1))
	_stretch(_header)
	_gear = _button(_header, "设置", "settings", "subtle", 36)
	_gear.size_flags_horizontal = Control.SIZE_SHRINK_END
	_gear.pressed.connect(_host._open_settings)
	var fullscreen := _button(_header, "全屏", "full", "subtle", 36)
	fullscreen.size_flags_horizontal = Control.SIZE_SHRINK_END
	fullscreen.pressed.connect(AppSettings.toggle_fullscreen)
	_pill(_header, "F11")
	_map_bar = _row(_root, 8)
	_label(_map_bar, "RMUC 2027", 18, PAPER, _spaced(_display, 1))
	_label(_map_bar, "比赛场地", 15, PAPER, _spaced(_bold, 1))
	_label(_map_bar, "    28 × 15 m      ", 15, MUTED, _display)
	var angles := ButtonGroup.new()
	var iso := _tab(_map_bar, angles, "立体", "cube", "seg", 38)
	plan_button = _tab(_map_bar, angles, "俯视", "plan", "seg", 38)
	for b in [iso, plan_button]:
		_fixed(b, 86)
	iso.button_pressed = true
	plan_button.toggled.connect(_change_angle)
	_footer = _row(_root, 9)
	_instructions = _row(_footer, 10)
	_pill(_instructions, "↑  ↓")
	_label(_instructions, "选择    ", 14, MUTED)
	_pill(_instructions, "Enter")
	_label(_instructions, "确认    ", 14, MUTED)
	_pill(_instructions, "Esc")
	_label(_instructions, "返回", 14, MUTED)
	_selector_keys = _row(_footer, 10)
	for hint in [["←  →", "选角"], ["拖动", "旋转机体"], ["V", "场地视角"], ["Esc", "返回"]]:
		_pill(_selector_keys, hint[0])
		_label(_selector_keys, hint[1] + "    ", 14, MUTED)
	_stretch(_footer)
	for item in ["RL 协同", "外置自瞄", "自动飞镖"]:
		var dot := _label(_footer, "●", 11, ENABLED, _regular)
		var txt := _label(_footer, item, 14, MUTED)
		_indicators.append([dot, txt])
		_space(_footer, 0).custom_minimum_size.x = 11
	_footer.draw.connect(func():
		_footer.draw_line(Vector2(0,-13), Vector2(_footer.size.x,-13), Color("96c6e435"), 1.0)
	)
	refresh_status()

func refresh_status() -> void:
	if operator_tab:
		operator_tab.text = "第一人称" if AppSettings.default_fpv else "第三人称"
	var switches := [AppSettings.enable_rl_bridge, AppSettings.enable_auto_aim, AppSettings.auto_darts]
	for i in _indicators.size():
		var on: bool = switches[i]
		_indicators[i][0].text = "●" if on else "○"
		_indicators[i][0].add_theme_color_override("font_color", ENABLED if on else DIM)
		_indicators[i][1].add_theme_color_override("font_color", PAPER if on else DIM)

func _section(id: String, width: float, title := "") -> VBoxContainer:
	var column := _column(_console_shell, 0)
	column.name = id
	column.custom_minimum_size.x = width
	_pages[id] = column
	if title != "":
		var up := _button(column, "返回", "M20 12H4m7-7-7 7 7 7", "subtle", 34)
		_fixed(up, 86)
		up.pressed.connect(back)
		_space(column, 14)
		_heading(column, title)
		_space(column, 31)
	return column

func _choice(column: VBoxContainer, id: String, title: String, action: Callable) -> void:
	if not _choices.has(id):
		_choices[id] = []
		_picked[id] = 0
	var list: Array = _choices[id]
	var index := list.size()
	var b := Choice.new()
	b.setup(title, _spaced(_regular, 4), _spaced(_bold, 4))
	b.focus_mode = Control.FOCUS_ALL
	b.mouse_entered.connect(_pick.bind(id, index))
	b.focus_entered.connect(_pick.bind(id, index))
	b.pressed.connect(action)
	list.append(b)
	column.add_child(b)
	_space(column, 5)

func _pick(id: String, index: int, snap := false) -> void:
	if id != page:
		return
	var list: Array = _choices[id]
	index = posmod(index, list.size())
	_picked[id] = index
	for i in list.size():
		if list[i].current != (index == i) or snap:
			list[i].highlight(index == i, snap)

func _build_home() -> void:
	var home := _section(HOME, 375)
	_image(home, _art(LOGO), Vector2(330, 76))
	_space(home, 11)
	var line := _row(home, 19)
	_image(line, _art(YEAR), Vector2(128, 34))
	var bar := ColorRect.new()
	bar.color = Color("527088")
	bar.custom_minimum_size = Vector2(1,21)
	bar.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	line.add_child(bar)
	_label(line, "选手端对抗模拟器", 15, Color("c5d6e2"), _spaced(_bold, 3))
	_space(home, 74)
	_choice(home, HOME, "本地练习", navigate.bind(LOCAL))
	_choice(home, HOME, "局域网对战", navigate.bind(LAN))
	_choice(home, HOME, "游戏设置", _host._open_settings)
	_choice(home, HOME, "操作指南", show_help)

func _build_local() -> void:
	var column := _section(LOCAL, 378, "本地练习")
	_choice(column, LOCAL, "人机模式", navigate.bind(QUICK))
	_label(column, "选择阵营与机体，直接进入 3 对 3 练习。", 15, MUTED)
	_space(column, 32)
	_choice(column, LOCAL, "开房间", navigate.bind(CUSTOM))
	_label(column, "选择角色和底盘，自由编排红蓝阵容。", 15, MUTED)

func selected_seat_index() -> int:
	return maxi(0, Portraits.ROLES.find(board.quick.driver))

func selected_role() -> String:
	return board.quick.driver

func _build_lan() -> void:
	var col := _section(LAN, 386, "局域网对战")
	_create = _launch(col, "创建房间")
	_create.pressed.connect(_host._on_host_lan)
	_space(col, 36)
	_divider(col)
	_space(col, 28)
	var label := _row(col, 0)
	_label(label, "房主 IP 地址", 16, PAPER, _bold)
	_stretch(label)
	_label(label, "端口  %d" % NetworkManager.DEFAULT_PORT, 14, MUTED)
	_space(col, 14)
	_host.ip_edit = _input_field(col)
	_host.ip_edit.custom_minimum_size.y = 52
	_host.ip_edit.add_theme_font_size_override("font_size", 18)
	_host.ip_edit.placeholder_text = "192.168.1.100"
	_host.ip_edit.max_length = 64
	_host.ip_edit.text_submitted.connect(func(_ip): _host._on_join_lan())
	_space(col, 16)
	_join = _button(col, "加入房间", "lan", "mode", 53)
	_join.add_theme_font_size_override("font_size", 18)
	_join.pressed.connect(func():
		if _connecting:
			NetworkManager.shutdown()
			connecting(false)
		else:
			_host._on_join_lan()
	)
	_space(col, 20)
	_host.status_lbl = _label(col, "", 14, MUTED)
	_host.status_lbl.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_host.status_lbl.custom_minimum_size.y = 46
	connecting(false)

func connecting(active: bool, msg := "") -> void:
	_connecting = active
	_create.disabled = active
	_host.ip_edit.editable = not active
	_join.text = "取消连接" if active else "加入房间"
	if active:
		_host.ip_edit.release_focus()
	_host.status_lbl.text = msg if msg != "" else "在同一局域网内输入房主地址，加入后选择席位。"

func _help_row(col: Control, pair: Array) -> void:
	var row := _row(col, 8)
	_label(row, pair[0], 15, MUTED)
	_stretch(row)
	_pill(row, pair[1])

func _build_help() -> void:
	var col := _section(HELP, 380, "操作指南")
	for pair in [["移动", "W A S D"], ["开火 / 自瞄", "左键  /  右键"], ["跳跃 / 小陀螺", "空格  /  Shift"],
			["17 mm / 42 mm 补弹", "O  /  I"], ["切换视角", "V"], ["自由观战 / 接管", "F3"],
			["切换己方机体", "F8"], ["对局设置 / 返回大厅", "F2"], ["局内详细操作", "F12"]]:
		_help_row(col, pair)
		_space(col, 14)
		_divider(col)
		_space(col, 13)

func show_help() -> void:
	if page == HELP:
		back()
	elif page != ROOM:
		_previous_help = page
		navigate(HELP)

func navigate(id: String, animate := true) -> void:
	if page == LAN and id != ROOM and _connecting:
		NetworkManager.shutdown()
		connecting(false)
	var focus := _root.get_viewport().gui_get_focus_owner()
	if focus:
		focus.release_focus()
	page = id
	var use_board := page in [QUICK, CUSTOM, ROOM]
	_gear.visible = page != HOME
	_console_shell.visible = not use_board
	_room_shell.visible = use_board
	for key in _pages:
		_pages[key].visible = key == page
	if page in [QUICK, CUSTOM]:
		board.open_local(page == QUICK)
	elif page == ROOM:
		board.prepare_online()
	elif page == LAN:
		connecting(false)
	if _choices.has(page):
		_pick(page, _picked[page], true)
	if _slide and _slide.is_valid():
		_slide.kill()
	var section: Control = _room_shell if use_board else _pages[page]
	section.modulate.a = 1.0
	if animate:
		_slide = _root.create_tween().set_parallel().set_trans(Tween.TRANS_QUAD).set_ease(Tween.EASE_OUT)
		_slide.tween_property(section, "modulate:a", 1.0, 0.18).from(0.0)
		_slide.tween_method(_resize_map, _wide, float(use_board), 0.36)
	else:
		_resize_map(float(use_board))
	_layout()
	_layout.call_deferred()

func back() -> void:
	if _room_shell.visible and board.editing():
		board.edit_lineup(false)
		return
	match page:
		QUICK, CUSTOM:
			navigate(LOCAL)
		ROOM:
			_host._on_leave_lan_room()
		HELP:
			navigate(_previous_help)
		LAN, LOCAL:
			navigate(HOME)

func show_room(enabled: bool) -> void:
	if enabled:
		connecting(false)
		navigate(ROOM)
	elif page == ROOM:
		board.online = false
		navigate(LAN)

func update_room_state(members: Dictionary, cfg: Dictionary, server: bool, me: int) -> void:
	if page == ROOM:
		board.update_network(members, cfg, server, me)

func handle_key(key: Key) -> bool:
	if key == KEY_ESCAPE:
		back()
		return true
	if _host.ip_edit.has_focus():
		return false
	if key == KEY_V:
		plan_button.button_group.get_buttons()[int(not plan_button.button_pressed)].button_pressed = true
		return true
	if key == KEY_F12:
		show_help()
		return true
	if _room_shell.visible and board.handle_key(key):
		return true
	if _choices.has(page):
		if key in [KEY_UP, KEY_DOWN]:
			var delta := 1 if key == KEY_DOWN else -1
			_choices[page][posmod(_picked[page] + delta, _choices[page].size())].grab_focus()
			return true
		if key in [KEY_ENTER, KEY_KP_ENTER]:
			var focus := _root.get_viewport().gui_get_focus_owner()
			if focus and not focus is Choice:
				return false
			_choices[page][_picked[page]].pressed.emit()
			return true
	return false

func _layout() -> void:
	var size := _root.size
	if size.y < 1.0:
		return
	_selector_keys.visible = _room_shell.visible and not board.editing()
	_instructions.visible = not _selector_keys.visible
	var margin := roundf(size.x * 0.045)
	for bar in [_header, _footer]:
		bar.size = Vector2(size.x - 2 * margin, 38)
	_header.position = Vector2(margin, 25)
	_footer.position = Vector2(margin, size.y - 57)
	_map_bar.reset_size()
	_map_bar.position = Vector2(size.x - margin - _map_bar.size.x, size.y - 145)
	var section: Control = _room_shell if _room_shell.visible else _pages[page]
	section.reset_size()
	var x := margin if _room_shell.visible else size.x * 0.063
	section.position = Vector2(roundf(x), roundf((size.y - section.size.y) * 0.49))
	_frame_preview()

func _resize_map(value: float) -> void:
	_wide = value
	_frame_preview()

func _change_angle(overhead: bool) -> void:
	if _angle_motion and _angle_motion.is_valid():
		_angle_motion.kill()
	_angle_motion = _root.create_tween().set_trans(Tween.TRANS_SINE).set_ease(Tween.EASE_IN_OUT)
	var distance := absf(_plan_weight - float(overhead))
	_angle_motion.tween_method(_set_angle, _plan_weight, float(overhead), maxf(0.15, 0.64 * distance))

func _set_angle(weight: float) -> void:
	_plan_weight = weight
	_frame_preview()

func _frame_preview() -> void:
	var screen := _root.size
	if screen.y < 1:
		return
	var yaw := deg_to_rad(lerpf(24, 0, _plan_weight))
	var pitch := deg_to_rad(lerpf(42, 90, _plan_weight))
	var axis := Basis.from_euler(Vector3(-pitch, yaw, 0))
	var left := lerpf(maxf(screen.x * 0.343, screen.x * 0.063 + 424), screen.x * 0.045 + 660, _wide)
	var right := screen.x * 0.958
	var extent := Vector2(right - left, screen.y - 267)
	var center := Vector2((right + left) * 0.5, screen.y * 0.474)
	var w := 28.8 * absf(axis.x.x) + 15.8 * absf(axis.x.z)
	var h := 28.8 * absf(axis.y.x) + 15.8 * absf(axis.y.z) + 2.9 * absf(axis.y.y)
	var mpp := maxf(w / extent.x, h / extent.y)
	var offset := center - screen * 0.5
	preview.size = mpp * screen.y
	preview.transform = Transform3D(axis, Vector3(14, 0.93, 7.5) + axis.z * 24.0 + (axis.y * offset.y - axis.x * offset.x) * mpp)
	if not _sky:
		return
	_sky.set_shader_parameter("center", center / screen)
	_sky.set_shader_parameter("footprint", Vector2(extent.x * 0.537, minf(extent.y * 0.52, extent.x * 0.364)) / screen)
	_sky.set_shader_parameter("overhead", _plan_weight)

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
	var style := _box(Color("101f2efc"), LINE_HI, 2, 28, 22)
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
	_label(title_box, "游戏设置", 20, PAPER, _bold)
	_label(title_box, "对局与操作偏好", 11, DIM, _mono)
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
	host.chk_auto_darts = _check(col, "本地对局自动发射飞镖")
	host.lbl_sens = _label(col, "", 13, MUTED)
	host.slider_sens = _slider(col, 0.001, 0.008, 0.0002)
	host.slider_sens.value_changed.connect(func(v: float) -> void:
		host.lbl_sens.text = "鼠标灵敏度    %.4f" % v
	)

	_space(col, 2)
	_divider(col)
	_label(col, "算法与外部桥接", 13, PAPER, _bold)
	var modules := _row(col, 12)
	host.chk_rl = _check(modules, "RL 协同决策")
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
