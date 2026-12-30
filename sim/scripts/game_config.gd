extends Node
## Global configuration, coordinate transforms, and 2027 RMUC data loader.

const Field = preload("res://scripts/field_layout.gd")
const ARENA_WIDTH := Field.SIZE.x
const ARENA_HEIGHT := Field.SIZE.y

var map_data: Dictionary = {}
var rules_data: Dictionary = {}
var nodes: Array = []
var node_by_id: Dictionary = {}

# Vehicle archetype definitions (aligned with RMUC 2027 V1.0.0)
const ARCHETYPES := {
	"tunnel_sentry": {
		"label": "龟龟哨兵 (Auto Sentry)",
		"chassis_config": "tunnel",
		"visual_model": "guigui_11",
		"robot_class": "sentry",
		"max_hp": 400.0,
		"base_speed": 2.15, # Balanced RMUC Sentry speed (~2.67 m/s mobile, ~2.97 m/s enh_mobile, ~1.33 m/s def/atk)
		"spin_speed": 6.5,
		"chassis_width": 0.44,
		"chassis_length": 0.46,
		"chassis_height": 0.225, # < 0.260m tunnel clearance!
		"can_jump": false,
		"jump_velocity": 0.0,
		"can_crawl_tunnel": true,
		"heat_limit": 260.0,
		"cooling_rate": 30.0,
		"fire_interval": 0.05,
		"bullet_speed": 25.0,
		"bullet_damage": 20.0, # RMUC 2027 Table 5-2, default armor
		"armor_glyph": "sentry",
		"initial_ammo": 300,
	},
	"tunnel_infantry": {
		"label": "4号龟龟 (Tunnel Infantry)",
		"chassis_config": "tunnel",
		"visual_model": "guigui_11",
		"robot_class": "infantry",
		"max_hp": 150.0, # Official RMUC 2027 Lv.1 Power Priority (150 -> 400 HP)
		"base_speed": 1.85, # Balanced realistic RMUC Infantry speed (1.85 -> 2.29 m/s)
		"spin_speed": 7.5,
		"chassis_width": 0.42,
		"chassis_length": 0.44,
		"chassis_height": 0.225, # < 0.260m tunnel clearance!
		"can_jump": false,
		"jump_velocity": 0.0,
		"can_crawl_tunnel": true,
		"heat_limit": 170.0, # Official RMUC Lv.1 Burst Priority (170 -> 260 heat pool)
		"cooling_rate": 5.0, # Official Lv.1 Burst Priority real slow cooling (5 -> 20 /s)
		"fire_interval": 0.05,
		"bullet_speed": 25.0,
		"bullet_damage": 20.0, # RMUC 2027 Table 5-2, default armor
		"armor_glyph": "4",
		"initial_ammo": 0, # Official RMUC 2027: Infantry starts with 0 ammo and must buy with team gold!
	},
	"leg_infantry": {
		"label": "3号串联腿 (Wheel-Leg Infantry)",
		"chassis_config": "leg",
		"visual_model": "serial_leg_26",
		"robot_class": "infantry",
		"max_hp": 150.0, # Official RMUC 2027 Lv.1 Power Priority (150 -> 400 HP)
		"base_speed": 2.05, # Balanced realistic RMUC Wheel-Leg speed (2.05 -> 2.54 m/s)
		"spin_speed": 8.0,
		"chassis_width": 0.44,
		"chassis_length": 0.44,
		"chassis_height": 0.34, # taller chassis; jumps over steps & vaults tunnels
		"can_jump": true,
		"jump_velocity": 3.65, # Snappy weighted RMUC wheel-leg hop (g=22.0 up / 28.0 down -> ~0.30m peak, zero moon-gravity float!)
		"can_crawl_tunnel": false,
		"heat_limit": 170.0, # Official RMUC Lv.1 Burst Priority (170 -> 260 heat pool)
		"cooling_rate": 5.0, # Official Lv.1 Burst Priority real slow cooling (5 -> 20 /s)
		"fire_interval": 0.05,
		"bullet_speed": 25.0,
		"bullet_damage": 20.0, # RMUC 2027 Table 5-2, default armor
		"armor_glyph": "3",
		"initial_ammo": 0, # Official RMUC 2027: Infantry starts with 0 ammo and must buy with team gold!
	},
}

# Official RMUC 2027 V1.0.0 Infantry Lv.1-10 (Power + Burst Priority) & Virtual Heavy Tech Core tables
const INF_XP_THRESHOLDS := [0.0, 550.0, 1100.0, 1650.0, 2200.0, 2750.0, 3300.0, 3850.0, 4400.0, 5000.0]
const INF_LEVEL_CAP_BY_TC := [5, 5, 7, 10, 10]
const INF_POWER_HP := [150.0, 175.0, 200.0, 225.0, 250.0, 275.0, 300.0, 325.0, 350.0, 400.0]
const INF_POWER_W := [60.0, 65.0, 70.0, 75.0, 80.0, 85.0, 90.0, 95.0, 100.0, 100.0]
const INF_BURST_COOLING := [5.0, 7.0, 9.0, 11.0, 12.0, 13.0, 14.0, 16.0, 18.0, 20.0]
const INF_BURST_HEAT_LIMIT := [170.0, 180.0, 190.0, 200.0, 210.0, 220.0, 230.0, 240.0, 250.0, 260.0]
const TC_UNLOCK_S := [0.0, 60.0, 120.0, 180.0]
const TC_BASE_TIME_S := [14.0, 22.0, 32.0, 42.0]
const TC_BASE_FAIL := [0.08, 0.16, 0.28, 0.42]
const TC_INC_STEP := [40.0, 20.0, 20.0, 40.0]
const TC_DEF_BONUS := [0.0, 0.0, 0.0, 0.25, 0.50]

const STANCES := {
	"mobile": {"speed_mult": 1.24, "speed_mult_decayed": 1.12, "cooling_mult": 0.333, "cooling_mult_decayed": 0.333, "def_bonus": 0.0, "def_bonus_decayed": 0.0, "vuln": 0.25, "enhanced": false},
	"attack": {"speed_mult": 0.62, "speed_mult_decayed": 0.62, "cooling_mult": 3.0, "cooling_mult_decayed": 2.0, "def_bonus": 0.0, "def_bonus_decayed": 0.0, "vuln": 0.25, "enhanced": false},
	"defense": {"speed_mult": 0.62, "speed_mult_decayed": 0.62, "cooling_mult": 0.333, "cooling_mult_decayed": 0.333, "def_bonus": 0.50, "def_bonus_decayed": 0.25, "vuln": 0.0, "enhanced": false},
	"enh_mobile": {"speed_mult": 1.38, "speed_mult_decayed": 1.38, "cooling_mult": 0.333, "cooling_mult_decayed": 0.333, "def_bonus": 0.0, "def_bonus_decayed": 0.0, "vuln": 0.25, "enhanced": true},
	"enh_attack": {"speed_mult": 0.62, "speed_mult_decayed": 0.62, "cooling_mult": 100.0, "cooling_mult_decayed": 100.0, "def_bonus": 0.0, "def_bonus_decayed": 0.0, "vuln": 0.25, "enhanced": true},
	"enh_defense": {"speed_mult": 0.62, "speed_mult_decayed": 0.62, "cooling_mult": 0.333, "cooling_mult_decayed": 0.333, "def_bonus": 0.99, "def_bonus_decayed": 0.99, "vuln": 0.0, "enhanced": true},
}

const CHASSIS := ["leg", "tunnel", "standard"]
const CHASSIS_NAMES := {"leg": "串联腿", "tunnel": "低姿四轮", "standard": "常规四轮"}

func default_chassis(seat: String) -> String:
	if seat == "hero":
		return "standard"
	return ARCHETYPES.get(seat, ARCHETYPES.tunnel_infantry).chassis_config

# Seat identity owns the armor, weapon and class. Only the selected chassis
# supplies the mesh, collision shape and traversal abilities.
func vehicle_spec(seat: String, chassis := "") -> Dictionary:
	var base: Dictionary = ARCHETYPES.get(seat, ARCHETYPES.tunnel_infantry)
	if chassis not in CHASSIS:
		chassis = default_chassis(seat)
	if seat != "hero" and base.chassis_config == chassis:
		return base
	var spec := base.duplicate()
	var drive: Dictionary = ARCHETYPES.leg_infantry if chassis == "leg" else ARCHETYPES.tunnel_infantry
	for key in ["visual_model", "chassis_width", "chassis_length", "can_jump", "jump_velocity"]:
		spec[key] = drive[key]
	spec.chassis_config = chassis
	spec.chassis_height = 0.34 if chassis == "standard" else drive.chassis_height
	spec.can_crawl_tunnel = chassis == "tunnel"
	if seat == "hero":
		# Training preset with the 42 mm launcher already installed.
		var heavy: Dictionary = rules_data.robot_classes.heavy
		spec.merge({"label": "1号英雄", "robot_class": "heavy", "armor_glyph": "1",
			"base_speed": heavy.speed_mps, "max_hp": heavy.max_hp, "heat_limit": 200.0,
			"cooling_rate": 40.0, "fire_interval": 1.0 / float(heavy.ammo_per_s),
			"bullet_speed": 16.0, "bullet_damage": float(heavy.dps_robot) / float(heavy.ammo_per_s),
			"structure_damage": float(heavy.dps_structure) / float(heavy.ammo_per_s)}, true)
	elif seat == "tunnel_sentry":
		spec.label = "7号哨兵"
	else:
		spec.label = "%s号%s" % [spec.armor_glyph, CHASSIS_NAMES[chassis]]
		spec.base_speed = 2.0 if chassis == "standard" else drive.base_speed
		spec.spin_speed = drive.spin_speed
	return spec

func _ready() -> void:
	_load_json_configs()

func _load_json_configs() -> void:
	var map_text := FileAccess.get_file_as_string("res://data/map_rmuc2027.json")
	if map_text != "":
		var parsed = JSON.parse_string(map_text)
		if typeof(parsed) == TYPE_DICTIONARY:
			map_data = parsed
			nodes = map_data.get("nodes", [])
			Field.align_nodes(nodes)
			node_by_id.clear()
			for i in range(nodes.size()):
				var n: Dictionary = nodes[i]
				n["idx"] = i
				node_by_id[n["id"]] = n

	var rules_text := FileAccess.get_file_as_string("res://data/rules_rmuc2027.json")
	if rules_text != "":
		var parsed = JSON.parse_string(rules_text)
		if typeof(parsed) == TYPE_DICTIONARY:
			rules_data = parsed

func rm_to_godot(x: float, y: float, z: float = 0.0) -> Vector3:
	return Vector3(x, z + Field.ground(y), ARENA_HEIGHT - y)

func godot_to_rm(pos: Vector3) -> Vector3:
	var y := ARENA_HEIGHT - pos.z
	return Vector3(pos.x, y, pos.y - Field.ground(y))

func get_node_godot_pos(node_id: String) -> Vector3:
	if node_by_id.has(node_id):
		var n: Dictionary = node_by_id[node_id]
		return rm_to_godot(float(n["x"]), float(n["y"]), float(n["z"]))
	return rm_to_godot(14.0, 7.5, 0.35)

func get_node_godot_pos_by_idx(idx: int) -> Vector3:
	if idx >= 0 and idx < nodes.size():
		var n: Dictionary = nodes[idx]
		return rm_to_godot(float(n["x"]), float(n["y"]), float(n["z"]))
	return rm_to_godot(14.0, 7.5, 0.35)

func nearest_node_idx(godot_pos: Vector3, team: String = "") -> int:
	var rm_pos := godot_to_rm(godot_pos)
	var best_idx := 0
	var best_d2 := INF
	var forbidden_tag := "forbidden_" + team if team != "" else ""
	for i in range(nodes.size()):
		var n: Dictionary = nodes[i]
		var tags: Array = n.get("tags", [])
		if (forbidden_tag != "" and tags.has(forbidden_tag)) or tags.has("assembly") or tags.has("tech_core") or tags.has("heavy_only"):
			continue
		var dx := rm_pos.x - float(n["x"])
		var dy := rm_pos.y - float(n["y"])
		var dz := (rm_pos.z - float(n["z"])) * 2.5
		var d2 := dx * dx + dy * dy + dz * dz
		if d2 < best_d2:
			best_d2 = d2
			best_idx = i
	return best_idx
