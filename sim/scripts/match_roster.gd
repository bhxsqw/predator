extends RefCounted
## The original seat IDs stay stable even when several robots use the same chassis.
const TEAMS := ["red", "blue"]
const SEATS := ["leg_infantry", "tunnel_infantry", "tunnel_sentry", "hero"]
const NUMBERS := [3, 4, 7, 1]
const NAMES := ["步兵", "步兵", "哨兵", "英雄"]
const SUFFIX := ["leg_1", "tunnel_1", "sentry", "hero"]
const OFFSETS := [Vector3(1.6, 0.15, -1.1), Vector3(1.6, 0.15, 1.1),
	Vector3(0.7, 0.15, -0.6), Vector3(1.65, 0.15, 0.0)]

# A local spectator or referee leaves every active vehicle with the AI.
var team := "red"
var driver := "leg_infantry"
var config := {}
var vacant := {}

func _init() -> void:
	reset()

func reset() -> void:
	team = "red"
	driver = "leg_infantry"
	config = {}
	vacant.clear()

static func enabled(cfg: Dictionary, side: String, seat: String) -> bool:
	return seat in SEATS and (seat != "hero" or cfg.get(side + "_hero", false))

static func chassis_key(side: String, seat: String) -> String:
	return "%s_%d_chassis" % [side, NUMBERS[SEATS.find(seat)]]

static func chassis(cfg: Dictionary, side: String, seat: String) -> String:
	var choice := str(cfg.get(chassis_key(side, seat), ""))
	return choice if choice in GameConfig.CHASSIS else GameConfig.default_chassis(seat)

static func definitions(cfg: Dictionary) -> Array[Dictionary]:
	var result: Array[Dictionary] = []
	for side in TEAMS:
		var red: bool = side == "red"
		for index in SEATS.size():
			var seat: String = SEATS[index]
			if not enabled(cfg, side, seat):
				continue
			var node := ("R_" if red else "B_") + ("SUPPLY" if index == 2 else "BASE")
			var offset: Vector3 = OFFSETS[index]
			if not red:
				offset = Vector3(-offset.x, offset.y, -offset.z)
			result.append({"id": side + "_" + SUFFIX[index], "team": side, "seat": seat,
				"key": side + ":" + seat, "pos": GameConfig.get_node_godot_pos(node) + offset,
				"chassis": chassis(cfg, side, seat)})
	return result

func mode(side: String, seat: String) -> String:
	if team == side and driver == seat:
		return "player"
	if not enabled(config, side, seat) or vacant.has(side + ":" + seat):
		return "off"
	return "ai"

func assign(side: String, seat: String, control: String) -> void:
	if side not in TEAMS or seat not in SEATS or control not in ["player", "ai", "off"]:
		return
	if control == "player":
		team = side
		driver = seat
	elif side == team and driver == seat:
		driver = "ob"
	if seat == "hero":
		config[side + "_hero"] = control != "off"
	if control == "off":
		vacant[side + ":" + seat] = true
	else:
		vacant.erase(side + ":" + seat)

func filled() -> Array[Dictionary]:
	return definitions(config).filter(func(slot): return not vacant.has(slot.key))
