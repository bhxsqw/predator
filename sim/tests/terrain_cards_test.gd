extends Node

const Cards = preload("res://scripts/terrain_cards.gd")
var failures := 0

func check(value, expected) -> void:
	if value != expected:
		failures += 1
		push_error("Got %s, expected %s" % [value, expected])

func _ready() -> void:
	for blue in [false, true]:
		for portal in GameConfig.Field.PORTALS:
			var path := []
			for offset in [-0.5, 0.0, 0.5]:
				var pt := GameConfig.Field.side(portal.p + portal.across.orthogonal() * offset, blue)
				var height: float = portal.floor
				if portal.id == "highway" and offset != 0:
					height = 0.0 if offset < 0 else 0.2
				path.append(Cards.detect(Vector3(pt.x, pt.y, height)))
			for reverse in 2:
				var probe := Cards.new()
				check(probe.sample(path[0], 0.0), "")
				check(probe.sample(path[1], 1.0), "")
				check(probe.sample(path[2], 3.0), "crawl_tunnel")
				check(probe.sample(path[2], 4.0), "")
				check(probe.sample(path[0], 5.0), "vault_tunnel")
				check(probe.sample(path[1], 6.0), "")
				check(probe.sample(path[0], 7.0), "")
				check(probe.sample(path[2], 10.01), "")
				path.reverse()
	var c := Cards.new()
	c.sample("RroadL", 0)
	check(c.sample("RroadH", 3), "highway")
	c.sample("BroadL", 15)
	check(c.sample("BroadH", 17.99), "")
	c.sample("RroadL", 17.99)
	check(c.sample("RroadH", 18), "highway")
	c.sample("RdeckL", 20)
	c.sample("other", 21)
	check(c.sample("RdeckH", 22), "")
	c.sample("RdeckL", 23)
	check(c.sample("BdeckH", 24), "")
	c.sample("RdeckL", 25)
	check(c.sample("RdeckH", 30), "highland")
	c.sample("RdeckL", 31)
	check(c.sample("RdeckH", 36.01), "")
	print("Terrain cards failures=", failures)
	get_tree().quit(int(failures > 0))
