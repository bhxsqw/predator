extends "res://scripts/lobby_style.gd"
## The same direct character select is used for practice, custom and LAN games.
## Only the secondary lineup view edits AI slots or match rules.
const Roster = preload("res://scripts/match_roster.gd")
const Card = preload("res://scripts/lobby_card.gd")
const Showcase = preload("res://scripts/lobby_showcase.gd")
const RULES := ["referee", "auto", "off"]
const TITLES := {
	"leg_infantry": ["轮腿步兵", "INFANTRY", "跳跃越障", "轮腿"],
	"three_tunnel": ["低姿步兵", "INFANTRY", "折叠过洞", "低姿"],
	"three_standard": ["四轮步兵", "INFANTRY", "常规四轮", "四轮"],
	"tunnel_infantry": ["低姿步兵", "INFANTRY", "折叠过洞", "低姿"],
	"tunnel_sentry": ["哨兵", "SENTRY", "六种姿态", "哨兵"],
	"hero": ["英雄", "HERO", "重型火力", "英雄"]
}
const TEAM_NAMES := {"red": "红方", "blue": "蓝方"}

var host: Node
var root: VBoxContainer
var online := false
var quick := Roster.new()
var _local := quick
var _side := "red"
var _index := 0
var _owner := ""
var _role := ""
var _config := {}
var _players := {}
var _server := false
var _syncing := false
var _selector: VBoxContainer
var _lineup: VBoxContainer
var _header: Label
var _back: Button
var _edit: Button
var _reset: Button
var _teams := {}
var _counts := {}
var _cards: Array[Card] = []
var _slots := {}
var _views := {}
var _chassis_tabs := {}
var _vehicle: Showcase
var _class: Label
var _nameplate: Label
var _trait: Label
var _armor: Label
var _caliber: Label
var _hint: Label
var _start: Button
var _tools: HBoxContainer
var _rules := {}
var _fill: CheckBox
var _address: Button
var _addresses: OptionButton
var _online_count: Label
var _summary: Label
var _auto_fill: Label
var _edit_help: Label

func build(parent: Control, controller: Node) -> VBoxContainer:
	host = controller
	root = _column(parent, 0)
	root.hide()
	root.custom_minimum_size.x = 608
	var header := _row(root, 10)
	_back = _button(header, "返回", "M20 12H4m7-7-7 7 7 7", "subtle", 34)
	_fixed(_back, 82)
	_back.pressed.connect(func(): host.menu.back())
	_label(header, "/", 20, LINE_HI, _display)
	_header = _label(header, "自建房间", 18, PAPER, _spaced(_bold, 2))
	_stretch(header)
	_online_count = _label(header, "", 14, MUTED)
	_address = _button(header, "复制 IP", "M9 9h12v12H9z M5 16H3V3h13v2", "subtle", 34)
	_fixed(_address, 167)
	_address.clip_text = true
	_address.tooltip_text = "点击复制房主 IP，可在阵容页切换地址"
	_address.pressed.connect(func():
		DisplayServer.clipboard_set(_addresses.get_item_text(_addresses.selected))
		_address.text = "已复制"
		await root.get_tree().create_timer(1.25).timeout
		if is_instance_valid(_address):
			_address.text = _addresses.get_item_text(_addresses.selected)
	)
	_reset = _button(header, "恢复默认", "", "subtle", 34)
	_fixed(_reset, 94)
	_reset.pressed.connect(func():
		_local.reset()
		_side = _local.team
		_index = 0
		_refresh_local()
	)
	_edit = _button(header, "阵容设置", "M3 4h7v6H3z M14 4h7v6h-7z M3 14h7v6H3z M14 14h7v6h-7z", "subtle", 34)
	_fixed(_edit, 110)
	_edit.pressed.connect(func(): edit_lineup(not _lineup.visible))
	_space(root, 20)
	_selector = _column(root, 0)
	_build_selector()
	_lineup = _column(root, 0)
	_build_lineup()
	_lineup.hide()
	_refresh_local()
	return root

func _build_selector() -> void:
	var top := _row(_selector, 8)
	for team in Roster.TEAMS:
		var b := _button(top, TEAM_NAMES[team], "M4 22V2m0 2Q8 1 12 4t8 0v10q-4 3-8 0t-8 0", "subtle", 43)
		_fixed(b, 111)
		b.add_theme_font_override("font", _spaced(_bold, 2))
		b.add_theme_font_size_override("font_size", 17)
		b.pressed.connect(choose_team.bind(team))
		_teams[team] = b
	_stretch(top)
	_summary = _label(top, "", 14, MUTED)
	_counts.red = _label(top, "", 24, TEAM_RED, _display)
	_label(top, " VS ", 15, DIM, _display)
	_counts.blue = _label(top, "", 24, TEAM_BLUE, _display)
	_divider(_selector)
	var stage := _row(_selector, 0)
	stage.custom_minimum_size.y = 306
	var details := _column(stage, 0)
	_fixed(details, 258)
	details.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	_class = _label(details, "", 19, PAPER, _spaced(_display, 3))
	_space(details, 4)
	_nameplate = _heading(details, "", 43)
	_space(details, 5)
	_trait = _label(details, "", 16, MUTED, _spaced(_regular, 2))
	_space(details, 23)
	var stats := _row(details, 9)
	_image(stats, _icon("M12 2l8 4v5q0 7-8 11Q4 18 4 11V6z", 18), Vector2(18,18)).modulate = MUTED
	_armor = _label(stats, "", 18, PAPER, _display)
	_space(stats, 0).custom_minimum_size.x = 6
	_image(stats, _icon("M8 16V7l4-5 4 5v9z M8 19h8v2H8z", 18), Vector2(18,18)).modulate = MUTED
	_caliber = _label(stats, "", 18, PAPER, _display)
	_space(details, 22)
	_build_chassis(details, "pick")
	_hint = _label(details, "", 14, ICE)
	_hint.custom_minimum_size.y = 35
	_vehicle = Showcase.new()
	stage.add_child(_vehicle)
	_vehicle.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	var italic := FontVariation.new()
	italic.base_font = _display
	italic.variation_transform = Transform2D(Vector2(1,0),Vector2(-0.17,1), Vector2.ZERO)
	_vehicle.setup(italic)
	var cards := _row(_selector, 12)
	for i in Roster.SEATS.size():
		var card := Card.new()
		card.setup(i, _bold, italic)
		cards.add_child(card)
		card.pressed.connect(choose.bind(i))
		_cards.append(card)
	_space(_selector, 28)
	var actions := _row(_selector, 4)
	var group := ButtonGroup.new()
	for entry in [["pilot", "出战", "pilot"], ["referee", "裁判视角", "ref"], ["ob", "自由观战", "watch"]]:
		var tab := _tab(actions, group, entry[1], entry[2], "seg", 40)
		tab.size_flags_vertical = Control.SIZE_SHRINK_CENTER
		tab.toggled.connect(_view_changed.bind(entry[0]))
		_views[entry[0]] = tab
	host.menu.operator_tab = _views.pilot
	host.menu.referee_tab = _views.referee
	host.menu.observer_tab = _views.ob
	_space(actions, 0).custom_minimum_size.x = 12
	_start = _launch(actions, "开始对战")
	_fixed(_start, 226)
	_start.pressed.connect(launch)

func _build_chassis(parent: Control, section: String) -> void:
	var tabs := _row(parent, 4)
	var buttons := []
	for i in Roster.TYPES.size():
		var b := _button(tabs, Roster.TYPES[i], "", "seg", 35)
		b.add_theme_font_override("font", _bold)
		b.add_theme_font_size_override("font_size", 14)
		b.pressed.connect(_chassis.bind(i, section))
		buttons.append(b)
	_chassis_tabs[section] = {"tabs": tabs, "buttons": buttons}

func _build_lineup() -> void:
	var info := _row(_lineup)
	_edit_help = _label(info, "", 15, MUTED)
	_stretch(info)
	_addresses = _option(info, [])
	_addresses.item_selected.connect(func(index: int): _address.text = _addresses.get_item_text(index))
	_fixed(_addresses, 184)
	for team in Roster.TEAMS:
		_space(_lineup, 16)
		var side_header := _row(_lineup, 6)
		_label(side_header, TEAM_NAMES[team], 19, _tint(team), _bold)
		_stretch(side_header)
		_label(side_header, "03  底盘  ", 14, MUTED)
		_build_chassis(side_header, team)
		_space(_lineup, 13)
		var slots := _row(_lineup, 12)
		for i in Roster.SEATS.size():
			var card := Card.new()
			card.setup(i, _bold, _display, true)
			card.pressed.connect(_toggle_slot.bind(team, i))
			slots.add_child(card)
			_slots[team + ":" + Roster.SEATS[i]] = card
	_space(_lineup, 21)
	_divider(_lineup)
	_tools = _row(_lineup, 10)
	_tools.custom_minimum_size.y = 62
	for key in ["dart_mode", "radar_mode"]:
		_label(_tools, "飞镖" if key == "dart_mode" else "雷达", 14, MUTED)
		var select := _option(_tools, ["裁判控制", "自动", "关闭"])
		_fixed(select, 115)
		select.item_selected.connect(_rule.bind(key))
		_rules[key] = select
		_stretch(_tools)
	_fill = _check(_tools, "空位补人机")
	_fill.size_flags_horizontal = Control.SIZE_SHRINK_END
	_fill.toggled.connect(func(value): NetworkManager.request_update_room_config({"fill_ai": value}))
	_space(_lineup, 18)
	var actions := _row(_lineup)
	_auto_fill = _label(actions, "更换角色后，原位置由人机接替。", 14, DIM)
	_stretch(actions)
	var done := _launch(actions, "返回选角")
	_fixed(done, 224)
	done.pressed.connect(edit_lineup.bind(false))

func _tint(team: String) -> Color:
	return TEAM_RED if team == "red" else TEAM_BLUE

func open_local(fast: bool) -> void:
	online = false
	_local = quick if fast else host.local_room
	_side = _local.team
	_index = maxi(0, Roster.SEATS.find(_local.driver))
	_header.text = "人机模式" if fast else "自建房间"
	_edit.visible = not fast
	_back.text = "返回"
	_players.clear()
	_online_count.hide()
	_address.hide()
	_tools.hide()
	_addresses.hide()
	_edit_help.text = "点击机体切换人机或空位"
	edit_lineup(false)

func edit_lineup(open: bool) -> void:
	_lineup.visible = open
	_selector.visible = not open
	_reset.visible = open and not online
	_edit.visible = not open and (online or _local != quick)
	_edit.text = "查看阵容" if online and not _server else "阵容设置"
	root.update_minimum_size()
	if online:
		_refresh()
	else:
		_refresh_local()
	host.menu._layout.call_deferred()

func editing() -> bool:
	return _lineup.visible

func choose_team(team: String) -> void:
	_side = team
	if online:
		_index = _first_available()
		if _owner == _side and _role in Roster.SEATS:
			_index = Roster.SEATS.find(_role)
		_refresh()
	elif _role in Roster.SEATS:
		choose(_index)
	else:
		_local.team = _side
		_refresh_local()

func choose(index: int) -> void:
	if index < 0 or index >= _cards.size() or not _cards[index].visible or _cards[index].disabled:
		return
	var seat: String = Roster.SEATS[index]
	if online:
		if seat == "hero" and _server and not Roster.enabled(_config, _side, seat):
			NetworkManager.request_update_room_config({_side + "_hero": true})
		NetworkManager.request_select_seat(_side, seat)
	else:
		_index = index
		_local.assign(_side, seat, "player")
		_refresh_local()

func _first_available() -> int:
	for i in Roster.SEATS.size():
		var seat: String = Roster.SEATS[i]
		if not _players.has(_side + ":" + seat) and Roster.enabled(_config, _side, seat):
			return i
	return 0

func _view_changed(active: bool, role: String) -> void:
	if not active or _syncing:
		return
	if role == "pilot":
		if _cards[_index].disabled:
			_index = _first_available()
		choose(_index)
		_refresh()
	elif online:
		NetworkManager.request_select_seat(role, role)
	else:
		_local.driver = role
		_refresh_local()

func _rule(index: int, key: String) -> void:
	NetworkManager.request_update_room_config({key: RULES[index]})

func _chassis(index: int, section: String) -> void:
	var key := (_side if section == "pick" else section) + "_chassis"
	if online:
		NetworkManager.request_update_room_config({key: Roster.CHASSIS[index]})
	else:
		_local.config[key] = Roster.CHASSIS[index]
		_refresh_local()

func _toggle_slot(team: String, index: int) -> void:
	var seat: String = Roster.SEATS[index]
	if online:
		if index == 3:
			NetworkManager.request_update_room_config({team + "_hero": not Roster.enabled(_config, team, seat)})
		return
	var state := _local.mode(team, seat)
	if state != "player":
		_local.assign(team, seat, "ai" if state == "off" else "off")
		_refresh_local()

func handle_key(key: Key) -> bool:
	if editing():
		return false
	var focus := root.get_viewport().gui_get_focus_owner()
	if key in [KEY_1, KEY_3, KEY_4, KEY_7]:
		choose([KEY_3, KEY_4, KEY_7, KEY_1].find(key))
		return true
	if key in [KEY_LEFT, KEY_RIGHT]:
		var step := 1 if key == KEY_RIGHT else -1
		for n in range(1, _cards.size() + 1):
			var i := posmod(_index + n * step, _cards.size())
			if _cards[i].visible and not _cards[i].disabled:
				_cards[i].grab_focus()
				choose(i)
				break
		return true
	if key in [KEY_ENTER, KEY_KP_ENTER] and (not focus or (focus is Card and focus.selected)):
		launch()
		return true
	return false

func launch() -> void:
	if not _start.is_visible_in_tree() or _start.disabled:
		return
	if online:
		host._on_start_room_match()
	else:
		host.custom_game = _local != quick
		host._on_start_singleplayer()

func _refresh_local() -> void:
	_server = false
	_owner = _local.team
	_role = _local.driver
	_config = _local.config
	_refresh()

func prepare_online() -> void:
	online = true
	_owner = ""
	_role = ""
	_index = 0
	_side = "red"
	_header.text = "联机房间"
	_back.text = "离开"
	_edit.show()
	_online_count.show()
	_addresses.clear()
	var addresses := PackedStringArray()
	if NetworkManager.is_host():
		for ip in IP.get_local_addresses():
			if ip.contains(":") or ip.begins_with("127.") or ip.begins_with("169.254."):
				continue
			# Prefer a client address over a local VM gateway if both are present.
			if ip.begins_with("192.168.") and not ip.ends_with(".1"):
				addresses.insert(0, ip)
			else:
				addresses.append(ip)
	else:
		addresses.append(host.ip_edit.text.strip_edges())
	if addresses.is_empty():
		addresses.append("127.0.0.1")
	for ip in addresses:
		_addresses.add_item(ip)
	_addresses.select(0)
	_addresses.show()
	_address.show()
	_address.text = _addresses.get_item_text(0)
	_tools.show()
	_server = NetworkManager.is_host()
	_selector.show()
	_lineup.hide()
	_reset.hide()
	_edit.text = "阵容设置" if _server else "查看阵容"
	_edit_help.text = "点击英雄位开放或关闭席位" if _server else "房间规则由房主设置"
	update_network(NetworkManager.room_members, NetworkManager.room_config, _server, NetworkManager.my_peer_id())

func update_network(members: Dictionary, cfg: Dictionary, server: bool, me: int) -> void:
	if not online or NetworkManager.match_in_progress:
		return
	_server = server
	_config = cfg
	var info: Dictionary = members.get(me, {})
	var own := str(info.get("role", ""))
	var team := str(info.get("team", ""))
	_players.clear()
	for id in members:
		var player: Dictionary = members[id]
		if player.role in Roster.SEATS:
			_players[player.team + ":" + player.role] = str(player.name)
	if own != _role or team != _owner:
		_role = own
		_owner = team
		if _owner in Roster.TEAMS:
			_side = _owner
			_index = maxi(0, Roster.SEATS.find(_role))
	_online_count.text = "%d 人在线" % members.size()
	for key in _rules:
		_rules[key].select(RULES.find(cfg.get(key, "referee")))
		_rules[key].disabled = not server
	_fill.set_pressed_no_signal(bool(cfg.get("fill_ai", true)))
	_fill.disabled = not server
	_refresh()

func _refresh() -> void:
	var fast := not online and _local == quick
	_syncing = true
	var mode := "pilot" if _role in Roster.SEATS else _role
	if _views.has(mode):
		_views[mode].button_pressed = true
	_syncing = false
	_auto_fill.visible = not online
	for team in Roster.TEAMS:
		var tint := _tint(team)
		var tab: Button = _teams[team]
		var on: bool = _side == team
		var base := _box(Color(tint, 0.11) if on else Color.TRANSPARENT, Color.TRANSPARENT, 0, 10)
		if on:
			base.border_color = tint
			base.border_width_bottom = 3
		tab.add_theme_stylebox_override("normal", base)
		tab.add_theme_color_override("font_color", tint if on else MUTED)
		tab.add_theme_color_override("icon_normal_color", tint if on else DIM)
		var count := 0
		for i in Roster.SEATS.size():
			count += _update_slot(team, i, fast)
		_counts[team].text = str(count)
	_summary.text = ""
	if online:
		if _owner != _side and _role in Roster.SEATS:
			_summary.text = "已选  %s %02d    " % [TEAM_NAMES[_owner], Roster.NUMBERS[Roster.SEATS.find(_role)]]
		elif _server:
			_summary.text = "房主    "
	for key in _chassis_tabs:
		var team: String = _side if key == "pick" else key
		var current := Roster.CHASSIS.find(Roster.chassis(_config, team))
		var buttons: Array = _chassis_tabs[key].buttons
		for i in buttons.size():
			var chosen := current == i
			var style := _box(Color("29445a") if chosen else Color("122231"), Color("91c7df") if chosen else LINE, 2, 7)
			for state in ["normal", "disabled"]:
				buttons[i].add_theme_stylebox_override(state, style)
			buttons[i].add_theme_color_override("font_color", ICE if chosen else MUTED)
			buttons[i].disabled = online and not _server
	var empty: bool = int(_counts.red.text) + int(_counts.blue.text) == 0
	_start.disabled = empty or (online and (not _server or _role.is_empty()))
	_start.text = "开始对战"
	if empty:
		_start.text = "暂无出战机体"
	elif online:
		_start.text = "开始比赛" if _server else "等待房主开局"
	elif _role == "referee":
		_start.text = "进入裁判席"
	elif _role == "ob":
		_start.text = "开始观战"
	if _selector.visible:
		_describe(fast)

func _update_slot(team: String, i: int, fast: bool) -> int:
	var seat: String = Roster.SEATS[i]
	var key := team + ":" + seat
	var selected := _owner == team and _role == seat
	var kind := Roster.chassis(_config, team) if i == 0 else seat
	var enabled := Roster.enabled(_config, team, seat)
	var occupied := _players.has(key)
	var active := (occupied or (enabled and _fill.button_pressed)) if online else _local.mode(team, seat) != "off"
	var status := "已选" if selected else ("人机" if active else "空位")
	if online and not selected:
		if occupied:
			status = _players[key]
		elif not enabled:
			status = "未开放"
		elif not active:
			status = "空位"
	var blocked := (not _server or i != 3 or occupied) if online else selected
	_slots[key].show_slot(team, kind, status, "", selected, not active, blocked, _tint(team))
	if team == _side:
		var disabled := online and ((occupied and not selected) or (not enabled and not _server) or _role == "")
		var note := status if online and (occupied or disabled) else ""
		_cards[i].visible = not fast or i < 3
		_cards[i].show_slot(team, kind, TITLES[kind][3], note, selected, disabled, disabled, _tint(team))
	return int(active)

func _describe(fast: bool) -> void:
	var seat: String = Roster.SEATS[_index]
	var kind := Roster.chassis(_config, _side) if _index == 0 else seat
	var no: int = Roster.NUMBERS[_index]
	var tint := _tint(_side)
	var spec := GameConfig.vehicle_spec(kind)
	_class.text = "%02d   /   %s" % [no, TITLES[kind][1]]
	_class.add_theme_color_override("font_color", tint)
	_nameplate.text = TITLES[kind][0]
	_trait.text = TITLES[kind][2]
	_armor.text = "%d HP" % int(spec.max_hp)
	_caliber.text = "42 mm" if no == 1 else "17 mm"
	var swap := not fast and _index == 0 and (not online or _server)
	_chassis_tabs.pick.tabs.visible = swap
	_hint.visible = not swap
	_hint.text = "I  补充 42 mm 弹丸" if no == 1 else "O  补充 17 mm 弹丸"
	if no == 7:
		_hint.text = "补给区自动补弹"
	if _role == "ob":
		_hint.text = "自由观战"
	elif _role == "referee":
		_hint.text = "裁判视角"
	if root.is_visible_in_tree():
		_vehicle.display(_side, kind, no, tint)
