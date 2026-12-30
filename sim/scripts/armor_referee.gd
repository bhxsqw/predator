extends RefCounted
## §5.1–5.2. Use the plate's local coordinates in metres from its lower left.
const MIN_INTERVAL := 0.05
var _last_hit := {}
var _shots := {"red": 0, "blue": 0}
var _points := {"red": [], "blue": []}
var _spent := {"red": 0, "blue": 0}
var _armor := {}

func record_shot(team: String) -> void:
	_shots[team] += 1

func accept(module: int, now: float, speed: float) -> bool:
	if speed <= 12.0 or now - float(_last_hit.get(module, -INF)) < MIN_INTERVAL - 0.000001:
		return false
	_last_hit[module] = now
	return true

static func _median(samples: Array) -> float:
	samples.sort()
	return (samples[(samples.size() - 1) >> 1] + samples[samples.size() >> 1]) * 0.5

func _center(team: String) -> Vector2:
	var pts: Array = _points[team]
	return Vector2(_median(pts.map(func(p): return p.x)), _median(pts.map(func(p): return p.y)))

func _accuracy(team: String) -> float:
	var pts: Array = _points[team]
	if pts.is_empty():
		return 0.0
	var center := _center(team)
	var sigma := _median(pts.map(func(p): return p.distance_to(center)))
	return float(pts.size()) / maxf(1, _shots[team]) / maxf(0.0001, sigma)

func reinforce(team: String, center: Vector2, now: float) -> bool:
	if _spent[team] >= floori(now / 60.0) or _points[team].size() < 10:
		return false
	var other := "blue" if team == "red" else "red"
	var a := _accuracy(team)
	var b := _accuracy(other)
	_armor[team] = {"center": center, "fraction": a*a / (2.0*b*b + a*a)}
	_spent[team] += 1
	return true

func auto_select(team: String, now: float) -> void:
	# Virtual radar chooses the median incoming impact when a charge is ready.
	var other := "blue" if team == "red" else "red"
	if _spent[team] < floori(now / 60.0) and _points[team].size() >= 10 and not _points[other].is_empty():
		reinforce(team, _center(other), now)

func score(shooter: String, target: String, point: Vector2, size: Vector2) -> float:
	_points[shooter].append(point)
	if not _armor.has(target):
		return 1.0
	var region: Dictionary = _armor[target]
	var radius_sq: float = size.x * size.y * region.fraction / PI
	return 0.5 if point.distance_squared_to(region.center) <= radius_sq else 1.5
