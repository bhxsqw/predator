extends Control
## Pilot display. All coordinates are in the game's expanding canvas, with
## the sights fixed on the camera axis even in a non-16:9 window.

const Portraits = preload("res://scripts/robot_portraits.gd")
const RED := Color("ff4149")
const BLUE := Color("18b5ff")
const INK := Color("09131ee6")
const WHITE := Color("f4fbff")
const SOFT := Color("c2d5e2")
const ICE := Color("94f7ff")
const GOLD := Color("ffd474")
const OK := Color("a6f887")
const ALERT := Color("ff6058")
const SHADOW := Color("02060bab")

@onready var hud: CanvasLayer = get_parent()
@onready var regular: Font = hud.regular
@onready var bold: Font = hud.bold
@onready var digits: Font = hud.num_bold
var _elapsed := 0.0

func _ready() -> void:
	mouse_filter = Control.MOUSE_FILTER_IGNORE
	texture_filter = CanvasItem.TEXTURE_FILTER_LINEAR_WITH_MIPMAPS

func refresh(delta: float) -> void:
	# The static sight is screen-centered. Sample telemetry at the network
	# snapshot rate without rebuilding text and polygons at the render rate.
	_elapsed += delta
	if _elapsed >= 1.0 / 30.0:
		_elapsed = 0.0
		queue_redraw()

func _draw() -> void:
	var robot: Node = hud.controlled_robot
	_gradient(Rect2(0, 0, size.x, 188), Color("02070fe0"), Color("02070f00"))
	_gradient(Rect2(0, size.y - 210, size.x, 210), Color("02070f00"), Color("02070fd4"))
	_draw_team("red", -1, RED, robot)
	_draw_team("blue", 1, BLUE, robot)
	_draw_clock()
	if not is_instance_valid(robot):
		_label(size.x * 0.5, size.y - 72, "等待房主分配车辆…", 18)
		return
	_draw_vehicle(robot)
	if robot.is_alive and not MatchRules.match_finished:
		_draw_sights(robot)
	if not hud.help_panel.visible:
		_draw_inputs()

func _label(x: float, y: float, text: String, px: int, color := WHITE, font: Font = null) -> void:
	var face := font if font else bold
	var at := Vector2(roundf(x) - 210, roundf(y))
	draw_string(face, at + Vector2(0, 1.5), text, HORIZONTAL_ALIGNMENT_CENTER, 420, px, SHADOW)
	draw_string(face, at, text, HORIZONTAL_ALIGNMENT_CENTER, 420, px, color)

func _gradient(rect: Rect2, top: Color, bottom: Color, skew := 0.0) -> void:
	var p := rect.position
	var end := rect.end
	draw_polygon(PackedVector2Array([
		p, Vector2(end.x, p.y), end + Vector2(skew, 0), Vector2(p.x + skew, end.y)
	]), PackedColorArray([top, top, bottom, bottom]))

func _bar(rect: Rect2, ratio: float, color: Color, skew: float, divisions := 0, reverse := false) -> void:
	_gradient(rect.grow(2), Color("07101afa"), Color("384457dd"), skew)
	_gradient(rect, Color("14212c"), Color("213747"), skew)
	var fill := rect
	fill.size.x *= clampf(ratio, 0.0, 1.0)
	if reverse:
		fill.position.x = rect.end.x - fill.size.x
	if fill.size.x > 0.0:
		_gradient(fill, color.lightened(0.25), color.darkened(0.21), skew)
		draw_line(fill.position, fill.position + Vector2(fill.size.x, 0), color.lightened(0.56), 1.4)
	for i in range(1, divisions):
		var p := rect.position + Vector2(rect.size.x * i / divisions, 0)
		draw_line(p, p + Vector2(skew, rect.size.y), Color("0711208a"), 1.5, true)

func _portrait(r: Node, box: Rect2, spot: Portraits.Placement) -> void:
	var tex := Portraits.portrait(r.team, r.archetype, spot)
	var scale_factor := minf(box.size.x / tex.get_width(), box.size.y / tex.get_height())
	var extent := tex.get_size() * scale_factor
	draw_texture_rect(tex, Rect2(box.get_center() - extent * 0.5, extent), false,
		Color.WHITE if r.is_alive else Color("898f9d"))

func _draw_clock() -> void:
	var cx := size.x * 0.5
	var seconds := ceili(maxf(0, MatchRules.duration_s - MatchRules.elapsed_s))
	var accent := ALERT if seconds <= 15 else (GOLD if seconds <= 60 else ICE)
	var frame := PackedVector2Array([
		Vector2(cx - 85, 0), Vector2(cx - 58, 55), Vector2(cx - 49, 62),
		Vector2(cx + 49, 62), Vector2(cx + 58, 55), Vector2(cx + 85, 0)
	])
	draw_colored_polygon(frame, INK)
	draw_polyline(frame, Color(accent, 0.7), 1.6, true)
	draw_line(Vector2(cx - 34, 62), Vector2(cx + 34, 62), accent, 3)
	_label(cx, 17, "剩余时间", 12, SOFT, regular)
	_label(cx, 50, "%02d:%02d" % [seconds / 60, seconds % 60], 34, accent if seconds <= 60 else WHITE, digits)
	var coin := Vector2(cx, 91)
	draw_circle(coin, 17, INK, true, -1, true)
	draw_circle(coin, 12, Color("976028"), true, -1, true)
	draw_circle(coin, 11, GOLD, false, 2, true)
	_label(cx, 97, "R", 16, GOLD, digits)

func _draw_team(team: String, side: int, tint: Color, player: Node) -> void:
	var state: Dictionary = MatchRules.team_state[team]
	var cx := size.x * 0.5
	var edge := minf(cx - 36, 880)
	var red := side < 0
	var badge := Vector2(cx + side * 170, 38)
	var value_x := cx + side * (edge - 63)
	var width := edge - 311.0
	# Base HP extends from each team's outer edge towards the clock.
	_gradient(Rect2(value_x - 64, 14, 128, 47), tint.darkened(0.68), INK, -side * 6)
	_gradient(Rect2(value_x + side * 60 - 2, 14, 4, 47), tint.lightened(0.35), tint, -side * 6)
	_label(value_x + side * 17, 47, str(ceili(state.base_hp)), 26, WHITE, digits)
	_label(value_x - side * 38, 44, "基地", 14, SOFT)
	var start := cx - edge + 132 if red else cx + 179
	_bar(Rect2(start, 27, width, 24), state.base_hp / MatchRules.BASE_MAX_HP, tint, side * 9, 10, not red)
	draw_circle(badge, 26, INK, true, -1, true)
	draw_circle(badge, 23, tint, true, -1, true)
	draw_circle(badge, 22, Color(WHITE, 0.35), false, 1.5, true)
	_label(badge.x, 45, "红" if red else "蓝", 19)
	var points_x := cx + side * 101
	_gradient(Rect2(points_x - 33 + side * 9, 10, 66, 46), Color(tint, 0.32), INK, -side * 13)
	_label(points_x + side * 6, 25, "占点", 12, SOFT, regular)
	_label(points_x, 49, str(roundi(state.control)), 22, WHITE, digits)

	var gold_x := cx + side * 52
	_gradient(Rect2(gold_x - 37, 77, 74, 28), Color(tint, 0.28), INK, -side * 7)
	_label(gold_x, 97, str(int(state.gold)), 17, WHITE, digits)
	var post_x := cx + side * 234
	_label(post_x, 89, "前哨站   %d" % ceili(state.outpost_hp), 14, SOFT)
	_bar(Rect2(post_x - 61, 97, 122, 5), state.outpost_hp / MatchRules.OUTPOST_MAX_HP, tint, side * 3, 0, not red)
	if state.base_armor_open or state.base_armor_temp_open_s > 0.0:
		_label(post_x, 124, "基地护甲展开", 14, GOLD)
	_draw_lineup(team, side, tint, edge, player)

func _draw_lineup(team: String, side: int, tint: Color, edge: float, player: Node) -> void:
	var roster := []
	for r in MatchRules.get_all_robots():
		if is_instance_valid(r) and r.team == team:
			roster.append(r)
	roster.sort_custom(func(a: Node, b: Node) -> bool:
		return Portraits.NUMBERS[a.archetype] > Portraits.NUMBERS[b.archetype]
	)
	# The LAN roster can have duplicate classes or more than three players.
	var slots := mini(4, roster.size())
	if roster.find(player) >= slots:
		roster[slots - 1] = player
	var step := minf(114.0, (edge - 307) / maxi(1, slots))
	for i in slots:
		var robot: Node = roster[i]
		var x := size.x * 0.5 + side * (edge - (i + 0.5) * step)
		_draw_unit(robot, x, side, tint, step - 9, robot == player)
		if is_instance_valid(player) and team == player.team and robot.is_alive:
			_draw_ammo(x - side * 7, robot.ammo)
	if roster.size() > slots:
		_label(size.x * 0.5 + side * (edge - 29), 166, "+%d" % (roster.size() - slots), 15)

func _draw_ammo(x: float, amount: int) -> void:
	_gradient(Rect2(x - 38, 131, 76, 19), Color("243445d9"), Color("07142068"), -6)
	for i in 3:
		var p := Vector2(x - 23 + 4 * i, 137)
		draw_rect(Rect2(p, Vector2(2.5, 8)), SOFT)
		draw_circle(p + Vector2(1.25, 0), 1.25, SOFT)
	_label(x + 6, 146, str(amount), 14, WHITE if amount else ALERT, digits)

func _draw_unit(r: Node, x: float, side: int, tint: Color, width: float, active: bool) -> void:
	var skew := -side * 16.0
	var left := x - width * 0.5 - skew * 0.5
	var base := Color(tint, 0.45) if active else Color("1f3343d9")
	_gradient(Rect2(left, 78, width, 49), base, INK, skew)
	if active:
		draw_line(Vector2(left, 77), Vector2(left + width, 77), WHITE, 2)
	_portrait(r, Rect2(x - 33 - side * 7, 65, 66, 48), Portraits.Placement.ROSTER)
	var num_x := x + side * (width * 0.5 - 12)
	_label(num_x, 111, str(Portraits.NUMBERS[r.archetype]), 23, WHITE if active else tint.lightened(0.46), digits)
	var title := str(r.spec.label).get_slice(" ", 0)
	if not r.is_alive:
		title = "%ds 复活" % ceili(r.respawn_timer) if r.respawn_timer > 0.0 else "已阵亡"
	_label(x - side * 9, 118, title, 13, WHITE if r.is_alive else SOFT)
	var hp_color := GOLD if r.invuln_timer > 0.0 else tint
	_bar(Rect2(left + skew + 1, 123, width - 2, 5), r.hp / r.max_hp, hp_color, -side * 2, roundi(r.max_hp / 50.0))

func _draw_vehicle(r: Node) -> void:
	var y := size.y - 108
	var tint := RED if r.team == "red" else BLUE
	var low: bool = r.is_alive and r.hp <= r.max_hp * 0.2
	var sentry: bool = r.archetype == "tunnel_sentry"
	if low:
		draw_polygon(PackedVector2Array([Vector2(0, y - 160), Vector2(604, size.y), Vector2(0, size.y)]),
			PackedColorArray([Color(RED, 0), Color(RED, 0), Color(RED, 0.56)]))
	var name_text := str(r.spec.label).get_slice(" ", 0)
	_label(178, y - 16, name_text, 20)
	var mode := "Lv.%d" % r.level
	if sentry:
		mode = r.STANCE_CN.get(r.stance, r.stance)
		if r.is_stance_decayed():
			mode += " · 衰减"
		elif r.stance_cd > 0.05:
			mode += "  %.1fs" % r.stance_cd
	_label(277, y - 17, mode, 17, GOLD if low else ICE)
	if not r.first_person:
		_label(376, y - 18, "第三人称", 14, SOFT)
	_bar(Rect2(121, y - 4, 284, 31), r.hp / r.max_hp, ALERT if low else tint, -16)
	_label(242, y + 20, "%d  /  %d" % [ceili(r.hp), r.max_hp], 23, WHITE, digits)
	_bar(Rect2(114, y + 35, 101, 5), 1.0 - r.heat / r.heat_limit, _heat_color(r), -3)
	_label(268, y + 43, "热量 %d/%d" % [ceili(r.heat), r.heat_limit], 13, _heat_color(r))
	var cool := "无热量" if r.stance == "enh_attack" else "冷却 %d/s" % roundi(r.get_effective_cooling_rate())
	_label(367, y + 43, cool, 13, SOFT)
	_portrait(r, Rect2(11, y - 55, 119, 102), Portraits.Placement.STATUS)
	var badge := Vector2(74, y + 32)
	draw_circle(badge, 17, INK, true, -1, true)
	draw_circle(badge, 17, tint.lightened(0.3), false, 1.8, true)
	_label(badge.x, badge.y + 7, str(Portraits.NUMBERS[r.archetype]), 21, WHITE, digits)
	_draw_modules(r, y + 80)
	var notices := PackedStringArray()
	if r.buyback_gun_lock_timer > 0:
		notices.append("禁火 %.1fs" % r.buyback_gun_lock_timer)
	elif r.invuln_timer > 0:
		notices.append("无敌 %ds" % ceili(r.invuln_timer))
	if MatchRules.is_team_double_vulnerable(r.team):
		notices.append("双倍易伤")
	if r.crossing_def_timer > 0.0:
		notices.append("跨越防御 +50%" if r.active_crossing_types.size() >= 2 else "跨越防御 +25%")
	if r.tunnel_cooling_timer > 0:
		notices.append("隧道冷却 %ds" % ceili(r.tunnel_cooling_timer))
	if not notices.is_empty():
		_label(204, y - 68, "   ".join(notices), 14, GOLD)
	if sentry:
		var budgets: Dictionary = r.enh_budgets
		_label(161, y - 96, "强化余时    机 %.0f    攻 %.0f    防 %.0f" % [
			budgets.enh_mobile, budgets.enh_attack, budgets.enh_defense], 14, SOFT)
		_label(353, y - 96, "补给弹库  %d" % r.sentry_free_ammo_bank, 14, SOFT)

func _draw_modules(r: Node, y: float) -> void:
	var folded: bool = r.tunnel_fold_state != "normal"
	var blocked: bool = folded or r.weakened or r.buyback_gun_lock_timer > 0
	var active := OK if r.is_alive else ALERT
	var aim := "自瞄待机"
	if r.auto_aim_active:
		aim = "自瞄锁定" if _locked(r) else "自瞄搜索"
	var modules := [
		["小陀螺" if r.spin_top_enabled else "底盘", ICE if r.spin_top_enabled else active],
		["云台折叠" if folded else "云台", GOLD if folded else active],
		["禁止发射" if blocked else "17 mm", ALERT if blocked or r.overheat_active else active],
		[aim, ICE if _locked(r) else (GOLD if r.auto_aim_active else SOFT)]
	]
	var x := 34.0
	for module in modules:
		_gradient(Rect2(x, y - 12, 5, 14), module[1], module[1].darkened(0.22), -6)
		var text_x := x + 12
		draw_string(bold, Vector2(text_x, y), module[0], HORIZONTAL_ALIGNMENT_LEFT, -1, 14, WHITE)
		x += 98

func _locked(r: Node) -> bool:
	return r.auto_aim_active and (r.ext_aim_valid or r._player_builtin_aim_locked or r._player_rune_aim_active)

func _heat_color(r: Node) -> Color:
	var heat: float = r.heat / r.heat_limit
	return ALERT if heat >= 0.75 else (GOLD if heat >= 0.5 else ICE)

func _draw_sights(r: Node) -> void:
	var center := size * 0.5
	var radius := minf(size.y * 0.36, size.x * 0.22)
	for angle in [0.0, PI]:
		draw_arc(center, radius, angle - 0.73, angle + 0.73, 60, Color(WHITE, 0.24), 1.0, true)
	var ring := 59.0
	draw_circle(center, ring, Color(INK, 0.19), false, 7.0, true)
	draw_circle(center, ring, Color(WHITE, 0.19), false, 4.0, true)
	var ratio := clampf(r.heat / r.heat_limit, 0.0, 1.0)
	if ratio > 0.0:
		var end := -PI * 0.5 + TAU * ratio
		draw_arc(center, ring, -PI * 0.5, end, ceili(96 * ratio) + 1, _heat_color(r), 4.5, true)
	if r.overheat_active and not r.weakened:
		_label(center.x, center.y + 92, "发射机构过热", 17, ALERT)
	var locked := _locked(r)
	var color := ICE if locked else (GOLD if r.auto_aim_active else WHITE)
	if hud.hit_flash_timer > 0:
		color = ALERT
	for d in [Vector2.LEFT, Vector2.RIGHT, Vector2.UP, Vector2.DOWN]:
		var inner: Vector2 = center + d * 5
		var outer: Vector2 = center + d * 16
		draw_line(inner, outer, SHADOW, 3.6)
		draw_line(inner, outer, color, 1.8)
	draw_circle(center, 1.5, color, true, -1, true)
	if locked or hud.hit_flash_timer > 0:
		for d in [Vector2(-1, -1), Vector2(1, -1), Vector2(-1, 1), Vector2(1, 1)]:
			if hud.hit_flash_timer > 0:
				draw_line(center + d * 6.0, center + d * 15.0, color, 2.6, true)
			else:
				var corner: Vector2 = center + d * 20
				draw_line(corner, corner - Vector2(d.x * 7, 0), color, 2.0)
				draw_line(corner, corner - Vector2(0, d.y * 7), color, 2.0)
	if hud.hit_flash_timer > 0 and hud.last_hit_damage > 0:
		_label(center.x + 40, center.y - 21, "-%d" % roundi(hud.last_hit_damage), 16, color, digits)
	_draw_shooter(r, center + Vector2(radius + 51, 0))

func _draw_shooter(r: Node, at: Vector2) -> void:
	var reserve := 0
	if MatchRules.is_at_own_active_fortress(r):
		reserve = int(MatchRules.get_fortress_reserve_remaining(r.team))
	var empty: bool = r.ammo < 1 and reserve < 1
	var col := ALERT if empty else (GOLD if r.ammo < 30 and reserve == 0 else WHITE)
	_gradient(Rect2(at.x - 45, at.y - 62, 90, 118), Color(INK, 0.40), Color(INK, 0.62))
	_label(at.x, at.y - 42, "初速  m/s", 13, SOFT, regular)
	_label(at.x, at.y - 16, "%.1f" % r.spec.bullet_speed, 22, WHITE, digits)
	_label(at.x, at.y + 8, "允许发弹量", 13, SOFT, regular)
	_label(at.x, at.y + 42, str(r.ammo), 29, col, digits)
	if reserve > 0:
		_label(at.x, at.y + 75, "堡垒备弹 +%d" % reserve, 14, ICE)
	elif empty:
		var hint := "补给区领弹"
		if r.archetype != "tunnel_sentry":
			hint = "[B] 买弹" if MatchRules.is_at_legal_ammo_exchange_zone(r) else "前往补给区"
		_label(at.x, at.y + 75, hint, 15, GOLD)

func _draw_inputs() -> void:
	var x := size.x - 297
	var y := size.y - 65
	for i in 4:
		var key: Key = [KEY_W, KEY_A, KEY_S, KEY_D][i]
		var pos := Vector2(x + [32, 0, 32, 64][i], y + [-31, 0, 0, 0][i])
		var down := Input.is_key_pressed(key)
		var rect := Rect2(pos, Vector2(28, 26))
		draw_rect(rect, Color(ICE, 0.35) if down else Color(INK, 0.55))
		draw_rect(rect, ICE if down else Color(WHITE, 0.4), false, 1)
		_label(pos.x + 14, pos.y + 19, "WASD"[i], 15, ICE if down else WHITE, digits)
	for i in 2:
		var mouse := Vector2(x + 122, y - 28 + i * 32)
		var down := Input.is_mouse_button_pressed(MOUSE_BUTTON_LEFT if i == 0 else MOUSE_BUTTON_RIGHT)
		draw_rect(Rect2(mouse, Vector2(16, 22)), Color(INK, 0.6))
		draw_rect(Rect2(mouse, Vector2(16, 22)), Color(WHITE, 0.7), false, 1)
		draw_rect(Rect2(mouse + Vector2(2 + 7 * i, 2), Vector2(5, 8)), ICE if down else SOFT)
		_label(mouse.x + 48, mouse.y + 17, "开火" if i == 0 else "自瞄", 14, ICE if down else WHITE)
	_label(x + 241, y - 10, "H   帮助", 14, SOFT)
	_label(x + 241, y + 20, "F2  设置", 14, SOFT)
