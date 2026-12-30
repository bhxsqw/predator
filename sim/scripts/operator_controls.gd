extends RefCounted
## 2026 student client shortcuts. Hitboxes use the same 1920 × 1080 coordinates
## as the HUD, independently of the window size and letterboxing.
signal panel_changed
signal request(action: String, amount: int)

const MAP := Rect2(480, 325, 960, 516)
const STEPS := [-100, -50, -20, -10, 10, 20, 50, 100]
const CONFIRM := Rect2(848, 666, 224, 36)
const YES := Rect2(856, 558, 96, 36)
const NO := Rect2(972, 558, 96, 36)
const RUNE_HOLD := 1.0

var panel := ""
var help := false
var scores := false
var damage := false
var quantity := 0
var pending := ""
var cursor := Vector2(-1, -1)
var marker_key := KEY_A
var marker := Vector2.ZERO
var marker_text := ""
var marker_until := 0.0
var rune_hold := -1.0

func select_panel(next: String) -> void:
	pending = ""
	quantity = 0
	rune_hold = -1.0
	scores = false
	help = false
	damage = false
	cursor = Vector2(-1, -1)
	marker_key = KEY_A
	if next != panel:
		panel = next
		panel_changed.emit()

func reset_vehicle() -> void:
	select_panel("")
	marker_until = 0.0

func uses_cursor() -> bool:
	return panel == "map" or panel == "supply" or panel == "hero"

func tick(r: Node, delta: float) -> void:
	if not r.is_alive or MatchRules.match_finished:
		rune_hold = -1.0
		if not panel.is_empty():
			select_panel("")
		return
	if rune_hold >= 0.0:
		if not MatchRules.can_open_rune(r):
			rune_hold = -1.0
			return
		rune_hold += delta
		if rune_hold >= RUNE_HOLD:
			rune_hold = -1.0
			request.emit("rune", 0)

func handle_key(e: InputEventKey, r: Node) -> bool:
	var key := e.keycode
	if key == KEY_NONE:
		key = e.physical_keycode
	if e.echo:
		return true
	if panel.is_empty():
		match key:
			KEY_TAB:
				scores = e.pressed
				return true
			KEY_QUOTELEFT, KEY_ASCIITILDE:
				damage = e.pressed
				return true
			KEY_F12:
				help = e.pressed
				return true
			KEY_F:
				rune_hold = 0.0 if e.pressed and MatchRules.can_open_rune(r) else -1.0
				return true
	if not e.pressed:
		return false
	if key == KEY_ESCAPE and not panel.is_empty():
		select_panel("")
		return true
	if not r.is_alive:
		if key == KEY_F1 or key == KEY_Y:
			request.emit("buyback" if key == KEY_F1 else "revive", 0)
			return true
		return false
	if key == KEY_M:
		select_panel("" if panel == "map" else "map")
		return true
	if panel == "map":
		if key >= KEY_A and key <= KEY_Z:
			marker_key = key
		return true
	if key in [KEY_O, KEY_I]:
		var next := "supply" if key == KEY_O else "hero"
		select_panel("" if panel == next else next)
		return true
	if key == KEY_H:
		if panel == "remote":
			select_panel("")
		elif MatchRules.remote_available(r, "remote_ammo") or MatchRules.remote_available(r, "remote_heal"):
			select_panel("remote")
		return true
	if panel.is_empty():
		match key:
			KEY_R:
				r.toggle_stand()
				return true
			KEY_X:
				if r.cad_rig.leg:
					r.face_leg_forward()
					return true
			KEY_Q, KEY_E:
				r.set_rune_mode(key == KEY_Q)
				return true
		return false
	if not pending.is_empty():
		if key == KEY_Y:
			_confirm()
		elif key == KEY_N:
			pending = ""
	elif panel == "remote" and e.ctrl_pressed:
		var action := "remote_heal" if key == KEY_1 else "remote_ammo"
		if key in [KEY_1, KEY_2] and MatchRules.remote_available(r, action):
			pending = action
	elif _matches_launcher(r) and key == KEY_ENTER:
		_begin_purchase(r)
	return true

func _matches_launcher(r: Node) -> bool:
	return panel == ("hero" if r.archetype == "hero" else "supply")

func step_rect(index: int) -> Rect2:
	var dx := 92 + (index - 4) * 64 if index >= 4 else -284 + index * 64
	return Rect2(960 + dx * 0.9 - 28.8, 557.1, 57.6, 57.6)

func click(pos: Vector2, r: Node) -> void:
	if panel == "map" and MAP.has_point(pos):
		marker = (pos - MAP.position) / MAP.size
		marker_text = OS.get_keycode_string(marker_key)
		marker_until = MatchRules.elapsed_s + 8.0
	elif _matches_launcher(r):
		if not pending.is_empty():
			if YES.has_point(pos):
				_confirm()
			elif NO.has_point(pos):
				pending = ""
		elif CONFIRM.has_point(pos):
			_begin_purchase(r)
		else:
			for i in STEPS.size():
				if step_rect(i).has_point(pos):
					quantity = clampi(quantity + STEPS[i], 0, MatchRules.supply_limit(r))
					return

func _begin_purchase(r: Node) -> void:
	if quantity > 0 and quantity <= MatchRules.supply_limit(r):
		pending = "buy_ammo"

func _confirm() -> void:
	request.emit(pending, quantity)
	select_panel("")
