extends RefCounted
## RMUC 2027 V1.0.0, chapter 4. Metres from the red supply corner.
## Heights are relative to the local PVC surface, see Fig. 4-6.

const SIZE := Vector2(28.0, 15.0)
const CROSS_FALL_DEG := 1.5 # midpoint of the specified 1°–2° range
const BASE := Vector2(2.411, 7.5)
const FORT := Vector2(6.571, 7.5)
const OUTPOST := Vector2(10.976, 3.600)
const VANTAGE := Vector2(1.4, 12.20)
const HALF_DECK := 7.740 / 2.0
const HALF_LENGTH := 10.820 / 2.0
const DECK_EDGE := 7.5 - HALF_LENGTH
const DECK_START := DECK_EDGE + 0.150 / tan(deg_to_rad(12.0))
const TRAP_X := 3.202
const FAR_START := TRAP_X + 6.682 + 2.717
const ROAD_X := 3.880
const HIGHWAY_X := ROAD_X + 3.902 + 1.148 + 0.6
const ROOF_DEPTH := 0.350
const FAR_X := FAR_START + 1.350 + ROOF_DEPTH / 2.0
const NEAR_X := FAR_X + 0.950
const NEAR_END := NEAR_X + ROOF_DEPTH / 2.0 + 0.400

# Position along the road is read from Figs. 4-5, 4-35, 4-38.
# 'across' is the width direction. Only the main road uses section A.
const PORTALS := [
	{"id": "highway", "p": Vector2(HIGHWAY_X, 2.615), "across": Vector2.RIGHT, "gap": 0.260, "depth": 0.390, "cap": 0.098},
	{"id": "far", "p": Vector2(FAR_X, 0.570), "across": Vector2.UP, "gap": 0.250, "depth": ROOF_DEPTH, "cap": 0.020},
	{"id": "near", "p": Vector2(NEAR_X, 1.540), "across": Vector2.UP, "gap": 0.250, "depth": ROOF_DEPTH, "cap": 0.020},
]

static func ground(y: float) -> float:
	return -absf(clampf(y, 0.0, SIZE.y) - 7.5) * tan(deg_to_rad(CROSS_FALL_DEG))

static func side(p: Vector2, blue: bool) -> Vector2:
	return SIZE - p if blue else p

static func in_portal(p: Vector2) -> bool:
	for portal in PORTALS:
		var offset: Vector2 = side(p, p.y > 7.5) - portal.p
		var axis: Vector2 = portal.across
		if absf(offset.dot(axis)) <= 0.4 and absf(offset.dot(axis.orthogonal())) <= float(portal.depth) / 2.0:
			return true
	return false

static func near_portal(p: Vector2, depth_pad: float = 0.58, width_pad: float = 0.10) -> bool:
	for portal in PORTALS:
		var offset: Vector2 = side(p, p.y > 7.5) - portal.p
		var axis: Vector2 = portal.across
		if absf(offset.dot(axis)) <= (0.4 + width_pad) and absf(offset.dot(axis.orthogonal())) <= (float(portal.depth) / 2.0 + depth_pad):
			return true
	return false

# Leave the imported 56-node graph and IDs intact. Override surveyed landmarks
# here so re-running the graph importer cannot replace the architectural plan.
static func align_nodes(nodes: Array) -> void:
	var anchors := {
		"BASE": [BASE, 0.0], "FORTRESS": [FORT, 0.15], "OUTPOST": [OUTPOST, 0.35],
		"VANTAGE": [VANTAGE, 0.8], "CENTRAL_BUFF": [Vector2(11.48, 7.50), 0.35],
		"HW_SOUTH": [Vector2(HIGHWAY_X, 1.65), 0.20], "HW_NORTH": [Vector2(HIGHWAY_X, 3.18), 0.0],
		"CENTRAL_RAMP": [Vector2(12.15, DECK_EDGE), 0.2],
		"NEAR_EXIT": [Vector2(28.0 - NEAR_END - 1.22, 13.46), 0.0],
		"TUNNEL_SOUTH": [Vector2(12.90, 0.57), 0.2],
		"TRAPEZOID_EXIT": [Vector2(12.90, 14.43), 0.2],
	}
	for node in nodes:
		var key: String = node.id.substr(2)
		if anchors.has(key):
			var anchor: Array = anchors[key]
			var p := side(anchor[0], node.team == "blue")
			node.x = p.x
			node.y = p.y
			node.z = anchor[1]
