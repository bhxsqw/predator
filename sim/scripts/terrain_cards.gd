extends RefCounted
## RMUC 2027 Fig. 5-23. Approximate reader footprints in field coordinates.
## Card events are instantaneous. Only sustained zone activations have a grace period.
const Field = preload("res://scripts/field_layout.gd")
var previous := ""
var start_card := ""
var start_s := 0.0
var inside := false
var road_ready_s := 0.0
var first_rewards := {}

static func upper_strip(p: Vector3, blue: bool) -> bool:
	if p.z < Field.DECK_HEIGHT - 0.01 or p.z > 0.45:
		return false
	var q := Field.side(Vector2(p.x, p.y), blue)
	# Strip down the edge of the central deck, bending with its northern ramp.
	if q.y < 5.05 or q.y > 12.35:
		return false
	var edge := 10.13 + maxf(0.0, q.y - 9.5) * 0.72
	return q.x >= edge - 0.06 and q.x <= edge + 1.37

static func detect(p: Vector3) -> String:
	var xy := Vector2(p.x, p.y)
	var north := p.y > 7.5
	var q := Field.side(xy, north)
	var prefix := "B" if north else "R"
	if q.y < 3.4:
		for portal in Field.PORTALS:
			var offset: Vector2 = q - portal.p
			var axis: Vector2 = portal.across
			if absf(offset.dot(axis)) > 0.4:
				continue
			var d := -offset.dot(axis.orthogonal())
			var id: String = prefix + portal.id
			if absf(d) <= portal.depth / 2.0:
				if absf(p.z - float(portal.floor)) < 0.13:
					return id + "i"
			elif absf(d) <= (0.97 if portal.id == "highway" and d > 0 else 0.79):
				var z: float = (0.0 if d > 0 else 0.2) if portal.id == "highway" else portal.floor
				if absf(p.z - z) < 0.14:
					return id + ("+" if d > 0 else "-")
		if absf(q.x - 8.24) <= 0.52:
			if absf(q.y - 2.53) <= 0.36 and absf(p.z) < 0.12:
				return prefix + "roadL"
			if absf(q.y - 1.62) <= 0.37 and absf(p.z - 0.20) < 0.13:
				return prefix + "roadH"
	for blue in [false, true]:
		q = Field.side(xy, blue)
		prefix = "B" if blue else "R"
		if upper_strip(p, blue):
			return prefix + "deckH"
		if absf(q.x - 8.79) <= 0.45 and absf(q.y - 7.5) <= 1.48 and absf(p.z) < 0.13:
			return prefix + "deckL"
	return ""

func interrupt() -> void:
	previous = ""
	start_card = ""
	inside = false

func sample(card: String, now: float) -> String:
	if card == previous:
		return ""
	previous = card
	if card.is_empty():
		return ""
	var key := card.left(-1)
	var kind := card.right(1)
	var paired := not start_card.is_empty() and start_card.left(-1) == key
	var age := now - start_s
	if kind == "i" and paired:
		inside = true
		return ""
	var result := ""
	if paired and age >= 0.0:
		if kind == "H" and start_card.ends_with("L"):
			if key.ends_with("deck") and age <= 5.000001:
				result = "highland"
			elif key.ends_with("road") and age <= 3.000001 and now >= road_ready_s:
				result = "highway"
				road_ready_s = now + 15.0
		elif kind in ["+", "-"] and card != start_card and age <= 3.000001:
			result = "crawl_tunnel" if inside else "vault_tunnel"
	# Any different card breaks the old sequence. An exit can start a return trip.
	start_card = card if kind in ["+", "-", "L"] else ""
	start_s = now
	inside = false
	return result
