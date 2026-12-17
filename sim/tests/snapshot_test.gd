extends SceneTree
const Snapshot = preload("res://scripts/snapshot_codec.gd")

func _init() -> void:
	var rng := RandomNumberGenerator.new()
	rng.seed = 2027
	var robots := []
	var state := {"elapsed_s":123.456, "running":true, "teams":{}, "territories":{}}
	for team in ["red","blue"]:
		state.teams[team] = {"base_hp":10000.0, "outpost_hp":1000.0, "control":0, "gold":800}
		for zone in ["_base","_outpost"]:
			state.territories[team+zone] = team
	for i in 19:
		if i in [0,2,3,6,12,18]:
			var frame := Snapshot.encode(robots,state)
			if Snapshot.decode(frame) != [robots,state] or (i <= 12 and frame.size()>1300):
				push_error("Snapshot round trip or size check failed")
				quit(1)
				return
			print("%d players: %d raw, %d compressed" % [i,var_to_bytes([robots,state]).size(),frame.size()])
		var team := "red" if i%2 == 0 else "blue"
		robots.append({"id":"%s_p%d_tunnel_infantry" % [team,rng.randi()], "team":team,
			"archetype":"tunnel_infantry","pos":[rng.randf()*28,rng.randf(),rng.randf()*15],
			"cy":rng.randf(),"gy":rng.randf(),"gp":rng.randf(),"hp":250.0,"max_hp":250.0,
			"heat":rng.randf()*100.0,"ammo":rng.randi_range(0,200),"alive":true,"stance":"mobile"})
	quit(0)
