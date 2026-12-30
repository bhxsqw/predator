extends RefCounted
## Fig. 5-23. One reader per robot. Keep raw geometry, activation grace and
## eligibility separate so disabled effects do not prevent territory capture.
const Field = preload("res://scripts/field_layout.gd")
const Cards = preload("res://scripts/terrain_cards.gd")
const GRACE_S := 2.0
var time_s := 0.0
var _readers := {}
var _holders := {}

func forget(id: String) -> void:
	_readers.erase(id)
	for key in _holders.keys():
		if _holders[key] == id and not key.ends_with("_CENTRAL_BUFF"):
			_holders.erase(key)

static func read_cards(p: Vector3) -> Array:
	var result := []
	for blue in [false, true]:
		var q := Field.side(Vector2(p.x, p.y), blue)
		var prefix := "B_" if blue else "R_"
		if q.distance_squared_to(Field.BASE) <= 2.3 * 2.3 and p.z < 0.22:
			result.append(prefix + "BASE")
		if q.distance_squared_to(Field.FORT) <= 1.28 * 1.28 and p.z >= 0.08 and p.z < 0.36:
			result.append(prefix + "FORTRESS")
		if q.distance_squared_to(Field.VANTAGE) <= 1.65 * 1.65 and absf(p.z - 0.8) <= 0.16:
			result.append(prefix + "VANTAGE")
		if q.distance_squared_to(Field.OUTPOST) <= 1.45 * 1.45 and p.z >= 0.29 and p.z <= 0.48:
			result.append(prefix + "OUTPOST")
		if Cards.upper_strip(p, blue):
			result.append(prefix + "CENTRAL_BUFF")
		if Field.touches_assembly(q, Vector2.ZERO, false):
			result.append(prefix + "ASSEMBLY")
		var supply := GameConfig.get_node_godot_pos(prefix + "SUPPLY")
		if GameConfig.rm_to_godot(p.x, p.y, p.z).distance_squared_to(supply) <= 2.4 * 2.4:
			result.append(prefix + "SUPPLY")
	return result

func release(key: String) -> void:
	_holders.erase(key)

func sample(r: Node) -> Dictionary:
	var reader: Dictionary = _readers.get(r.robot_id, {})
	if reader.is_empty():
		reader = {"pos": Vector3.INF, "raw": [], "until": {}}
		_readers[r.robot_id] = reader
	if reader.pos != r.global_position:
		reader.pos = r.global_position
		reader.raw = read_cards(GameConfig.godot_to_rm(reader.pos))
	for key in reader.raw:
		reader.until[key] = time_s + GRACE_S
	return reader

func active(r: Node, key: String) -> bool:
	if not is_instance_valid(r) or not r.is_alive:
		return false
	return float(sample(r).until.get(key, 0.0)) > time_s + 0.000001

# Central strips belong to the first side, a defending fortress to one robot.
func claim(r: Node, key: String, roster: Dictionary, shared: bool) -> bool:
	if r.weakened or not active(r, key):
		return false
	var holder: Node = roster.get(_holders.get(key, ""))
	if not is_instance_valid(holder) or holder.weakened or not active(holder, key):
		if shared and is_instance_valid(holder):
			for teammate in roster.values():
				if teammate.team == holder.team and not teammate.weakened and active(teammate, key):
					holder = teammate
					break
		if not is_instance_valid(holder) or holder.weakened or not active(holder, key):
			holder = r
		_holders[key] = holder.robot_id
	return r.team == holder.team if shared else r == holder
