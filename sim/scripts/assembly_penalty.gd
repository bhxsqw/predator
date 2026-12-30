extends RefCounted
## Per-robot referee state for the central assembly pads (RMUC 2027 R57).
const FIRST_S := 3.0
const REPEAT_S := 5.0
const CARD_LIMIT := 3

var next_card_s := -1.0 # Negative outside the opposing pad.
var yellow_cards := 0
var screen_s := 0.0
var chassis_s := 0.0
var ejected: bool:
	get: return yellow_cards >= CARD_LIMIT

var _last_card_s := -INF
var _hp_fraction := 0.15

func tick(delta: float) -> void:
	screen_s = maxf(0.0, screen_s - delta)
	chassis_s = maxf(0.0, chassis_s - delta)

func check_entry(robot: Node, delta: float) -> bool:
	if not robot.is_alive:
		next_card_s = -1.0
		return false
	var p := GameConfig.godot_to_rm(robot.global_position)
	var inside := GameConfig.Field.touches_assembly(Vector2(p.x, p.y), robot.chassis_half_size, robot.team == "red")
	if not inside:
		next_card_s = -1.0
		return false
	if next_card_s < 0.0:
		next_card_s = FIRST_S
	next_card_s -= delta
	# R57 specifies more than three seconds. Do not turn roundoff at
	# exactly 3 seconds into a warning, or restart the timer at zero.
	if next_card_s >= -0.000001:
		next_card_s = maxf(0.0, next_card_s)
		return false
	next_card_s += REPEAT_S
	return true

func issue_card(robot: Node, roster: Array, now: float) -> void:
	# Table 7-2. Cards accumulate across separate visits and ordinary deaths.
	yellow_cards += 1
	_hp_fraction = _hp_fraction * 2.0 if now - _last_card_s <= 30.0 else 0.15
	_last_card_s = now
	for other in roster:
		if not is_instance_valid(other) or other.team != robot.team or not other.is_alive:
			continue
		var fraction := _hp_fraction if other == robot else 0.05
		other.hp = maxf(1.0, other.hp - other.max_hp * fraction)
		if other != robot:
			other.penalty.screen_s += 2.0
		elif robot.archetype == "tunnel_sentry":
			chassis_s += 2.0
		else:
			screen_s += 5.0
	if ejected:
		next_card_s = -1.0
		robot.eject_from_match()

func snapshot() -> Array:
	return [yellow_cards, next_card_s, screen_s, chassis_s]

func restore(data: Array) -> void:
	const CLEAR := [0, -1.0, 0.0, 0.0]
	if data.size() != CLEAR.size():
		data = CLEAR
	yellow_cards = data[0]
	next_card_s = data[1]
	screen_s = data[2]
	chassis_s = data[3]
