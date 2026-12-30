extends RefCounted
## RMUC 2027 §5.6.3. The faces have independent attempts but share one physical shaft.
signal large_activated(team: String)

const UNIFORM_SPEED := PI / 3.0
const BLACKOUT := 0.10
const GROUP_TIME := 2.5
const EXTRA_TIME := 1.0
const DURATIONS := [30, 35, 40, 45, 50, 60]
const MIN_NORMAL_SPEED := 12.0
const PLATE_RADIUS := 0.150
const INITIAL_SIDE := {
	"window_type": "small", "chances": 1, "spent": 0, "large_wins": 0,
	"operator_until": 0.0, "initiator": "", "targets": [], "lit_blades": [],
	"lit_count": 0, "next_group": 0.0, "deadline": 0.0, "first_hit": -1,
	"hits": 0, "ring_total": 0, "buff_type": "", "buff_until": 0.0,
	"buff_remaining_s": 0.0, "attack": 1.0, "defense": 0.0, "cooling": 1.0,
	"extra_xp": 0.0,
}

var teams: Dictionary
var shaft: Dictionary
var _clock := 0.0

func _init() -> void:
	reset()

func reset() -> void:
	_clock = 0.0
	shaft = {"angle": 0.0, "sign": [-1.0, 1.0].pick_random(), "variable": false,
		"t": 0.0, "a": 0.0, "w": 1.0}
	teams = {"red": INITIAL_SIDE.duplicate(true), "blue": INITIAL_SIDE.duplicate(true)}

func snapshot_teams(compact: bool) -> Dictionary:
	var data := teams.duplicate(true)
	if compact:
		for team in data:
			for key in INITIAL_SIDE:
				if data[team][key] == INITIAL_SIDE[key]:
					data[team].erase(key)
	return data

func restore_teams(data: Dictionary) -> void:
	# Each LAN frame is independent. A cleared target or expired buff
	# must go back to its initial value even if the previous packet was lost.
	for team in ["red", "blue"]:
		teams[team] = INITIAL_SIDE.duplicate(true)
		teams[team].merge(data[team], true)

func can_start(team: String) -> bool:
	var s: Dictionary = teams[team]
	return s.chances > 0 and s.operator_until == 0.0 and s.buff_type == ""

func start(team: String, robot_id: String) -> bool:
	if not can_start(team):
		return false
	var s: Dictionary = teams[team]
	s.chances -= 1
	s.spent += 1
	s.initiator = robot_id
	s.operator_until = _clock + 20.0
	_light_group(s, _clock)
	_sync_speed()
	return true

func _clear_progress(s: Dictionary) -> void:
	s.targets.clear()
	s.lit_blades.clear()
	s.lit_count = 0
	s.hits = 0
	s.ring_total = 0
	s.next_group = 0.0
	s.first_hit = -1
	s.deadline = 0.0

func _light_group(s: Dictionary, now: float) -> void:
	var candidates := [0, 1, 2, 3, 4]
	for idx in s.lit_blades:
		candidates.erase(idx)
	candidates.shuffle()
	s.targets = candidates.slice(0, 2 if s.window_type == "large" else 1)
	s.first_hit = -1
	s.next_group = 0.0
	s.deadline = now + GROUP_TIME

func _blackout(s: Dictionary, now: float) -> void:
	s.targets.clear()
	s.first_hit = -1
	s.next_group = now + BLACKOUT

func _finish_group(team: String, now: float) -> void:
	var s: Dictionary = teams[team]
	s.lit_count += 1
	if s.lit_count < 5:
		_blackout(s, now)
		return
	s.targets.clear()
	s.first_hit = -1
	s.operator_until = 0.0
	s.initiator = ""
	s.buff_type = s.window_type
	s.defense = 0.25
	if s.buff_type == "small":
		s.buff_remaining_s = 45.0
		s.extra_xp = 1200.0
	else:
		s.large_wins += 1
		var avg := float(s.ring_total) / float(s.hits)
		s.attack = 3.0 if avg > 9.0 else (2.0 if avg > 7.0 else 1.5)
		s.defense = 0.50 if avg > 9.0 else 0.25
		s.cooling = 5.0 if avg > 9.0 else (3.0 if avg > 8.0 else (2.0 if avg > 3.0 else 1.0))
		s.buff_remaining_s = float(DURATIONS[s.hits - 5])
	s.buff_until = now + s.buff_remaining_s
	if s.buff_type == "large":
		large_activated.emit(team)
	_sync_speed()

# Table 5-24. The sensor reports radial distance to the nearest millimetre.
static func ring(radius_m: float) -> int:
	if radius_m > PLATE_RADIUS or radius_m < 0.0:
		return 0
	return clampi(11 - ceili(roundf(radius_m * 1000.0) / 15.0), 1, 10)

func hit(team: String, idx: int, radius_m: float) -> bool:
	var s: Dictionary = teams[team]
	var score := ring(radius_m)
	if s.targets.is_empty() or idx < 0 or idx >= 5 or score < 1 + 3 * int(s.large_wins):
		return false
	if idx == s.first_hit:
		return false # A burst on the first plate cannot score twice.
	if idx not in s.targets:
		_clear_progress(s)
		_blackout(s, _clock)
		return false
	s.targets.erase(idx)
	s.hits += 1
	s.ring_total += score
	if s.window_type == "small":
		s.lit_blades.append(idx)
	elif not s.targets.is_empty():
		s.first_hit = idx
		s.deadline = _clock + EXTRA_TIME
		return true
	_finish_group(team, _clock)
	return true

func _advance_side(team: String, now: float) -> void:
	var s: Dictionary = teams[team]
	var large := now >= 180.0
	if large and s.window_type == "small":
		s.window_type = "large"
		s.spent = 0
		if s.operator_until > 0.0:
			s.operator_until = 0.0
			s.initiator = ""
			_clear_progress(s)
	var earned := 1 + int(now >= 90.0)
	if large:
		earned = 1 + int(now >= 255.0) + int(now >= 330.0)
	s.chances = earned - s.spent
	if s.operator_until > 0.0:
		if now >= s.operator_until:
			if s.first_hit >= 0 and s.lit_count == 4:
				_finish_group(team, s.operator_until)
			else:
				s.operator_until = 0.0
				s.initiator = ""
				_clear_progress(s)
		elif s.next_group > 0.0:
			if now >= s.next_group:
				_light_group(s, s.next_group)
		elif now >= s.deadline:
			if s.first_hit >= 0:
				_finish_group(team, s.deadline)
			else:
				var timeout: float = s.deadline
				_clear_progress(s)
				_blackout(s, timeout)
	if s.buff_type != "":
		s.buff_remaining_s = maxf(0.0, s.buff_until - now)
		if s.buff_remaining_s == 0.0:
			s.buff_type = ""
			s.attack = 1.0
			s.defense = 0.0
			s.cooling = 1.0
			s.extra_xp = 0.0
			_clear_progress(s)

func _sync_speed() -> void:
	var variable := false
	for s in teams.values():
		if s.window_type == "large" and s.operator_until > 0.0:
			variable = true
	if variable and not shaft.variable:
		shaft.t = 0.0
		shaft.a = randf_range(0.780, 1.045)
		shaft.w = randf_range(1.884, 2.000)
	shaft.variable = variable

# Exact integral of a*sin(w*t) + 2.090-a, used by physics and the aiming predictor.
func travel(seconds: float) -> float:
	if not shaft.variable:
		return shaft.sign * UNIFORM_SPEED * seconds
	var a: float = shaft.a
	var w: float = shaft.w
	var t: float = shaft.t
	return shaft.sign * ((2.090 - a) * seconds + a / w * (cos(w * t) - cos(w * (t + seconds))))

func advance_shaft(seconds: float) -> void:
	shaft.angle = fposmod(shaft.angle + travel(seconds), TAU)
	if shaft.variable:
		shaft.t += seconds

func advance(now: float) -> void:
	# Stop at every transition, even if a slow frame crosses the entire blackout.
	# Integrate up to the exact instant a large attempt ends before returning to 10 rpm.
	while _clock < now:
		var stop := now
		for s in teams.values():
			if s.operator_until > 0.0:
				var due: float = s.next_group if s.next_group > 0.0 else s.deadline
				stop = minf(stop, minf(due, s.operator_until))
		advance_shaft(stop - _clock)
		_clock = stop
		for team in teams:
			_advance_side(team, stop)
		_sync_speed()
