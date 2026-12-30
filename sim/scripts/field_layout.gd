extends RefCounted
## RMUC 2027 V1.0.0, chapter 4. Metres from the red supply corner.
## Heights are relative to the local PVC surface, see Fig. 4-6.

const SIZE := Vector2(28.0, 15.0)
const CROSS_FALL_DEG := 1.5 # midpoint of the specified 1°–2° range
const BASE := Vector2(2.4145, 7.5)
const FORT := Vector2(6.571, 7.5)
# Outside of the red assembly marking in plan, clockwise (Figs. 4-29, 7-1).
# The ramps and the centre plinth are outside the two restricted polygons.
const ASSEMBLY := [
	Vector2(12.0899, 7.6733), Vector2(12.0899, 8.0559), Vector2(13.1701, 8.9642),
	Vector2(14.2771, 8.6539), Vector2(12.7459, 7.1228),
]
const OUTPOST := Vector2(10.9, 3.6354)
const VANTAGE := Vector2(1.4, 12.157)
const HALF_DECK := 7.740 / 2.0
const HALF_LENGTH := 10.820 / 2.0
const DECK_EDGE := 7.5 - HALF_LENGTH
const DECK_HEIGHT := 0.30
const DECK_START := 2.642
const TRAP_X := 3.10
const FAR_START := 12.601
const ROAD_X := 3.7
const ROAD_END := 7.665
const HIGHWAY_X := 9.314
const FAR_X := 13.976
const NEAR_X := 14.926
const NEAR_END := 13.301

# Measured at the crossing centre. The highway descends inside its portal.
const PORTALS := [
	{"id": "highway", "p": Vector2(HIGHWAY_X, 2.258), "across": Vector2.RIGHT, "depth": 0.350, "floor": 0.155, "soffit": 0.460},
	{"id": "far", "p": Vector2(FAR_X, 0.57), "across": Vector2.UP, "depth": 0.350, "floor": 0.200, "soffit": 0.450},
	{"id": "near", "p": Vector2(NEAR_X, 1.54), "across": Vector2.UP, "depth": 0.350, "floor": 0.0, "soffit": 0.250},
]

static func ground(y: float) -> float:
	return -absf(clampf(y, 0.0, SIZE.y) - 7.5) * tan(deg_to_rad(CROSS_FALL_DEG))

static func side(p: Vector2, blue: bool) -> Vector2:
	return SIZE - p if blue else p

static func touches_assembly(p: Vector2, half_size: Vector2, blue: bool) -> bool:
	# The robot's physical box is axis aligned even when the visual chassis
	# spins. Test both box axes and all polygon normals, including contact.
	var q := side(p, blue)
	if q.x + half_size.x < ASSEMBLY[0].x or q.x - half_size.x > ASSEMBLY[3].x:
		return false
	if q.y + half_size.y < ASSEMBLY[4].y or q.y - half_size.y > ASSEMBLY[2].y:
		return false
	var prev: Vector2 = ASSEMBLY.back()
	for point: Vector2 in ASSEMBLY:
		var edge := point - prev
		if edge.cross(q - prev) > edge.orthogonal().abs().dot(half_size):
			return false
		prev = point
	return true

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
		"BASE": [BASE, 0.0], "FORTRESS": [FORT, 0.15], "OUTPOST": [OUTPOST, DECK_HEIGHT],
		"VANTAGE": [VANTAGE, 0.8], "CENTRAL_BUFF": [Vector2(11.48, 7.50), DECK_HEIGHT],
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
