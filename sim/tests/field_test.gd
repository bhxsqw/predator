extends Node3D
## Independent physics measurements. No network, robots or external bridges.
const F = preload("res://scripts/field_layout.gd")
const Terrain = preload("res://scripts/arena_terrain.gd")
const Robot = preload("res://scripts/robot_controller.gd")
var space: PhysicsDirectSpaceState3D
var failures := 0
var count := 0

func _check(cond: bool, message: String) -> void:
	count += 1
	if not cond:
		failures += 1
		push_error(message)

func _near(actual: float, expected: float, label: String, tolerance := 0.002) -> void:
	_check(absf(actual - expected) < tolerance, "%s: %.5f != %.5f" % [label, actual, expected])

func _ray(a: Vector3, b: Vector3) -> Vector3:
	var query := PhysicsRayQueryParameters3D.create(a,b,1)
	query.hit_back_faces = false
	var hit := space.intersect_ray(query)
	if hit.is_empty():
		_check(false, "No front face from %s to %s" % [a,b])
		return Vector3.INF
	return hit.position

func _height(p: Vector2, start := 3.1, end := -0.3) -> float:
	var origin := GameConfig.rm_to_godot(p.x,p.y,0)
	return _ray(origin+Vector3.UP*start,origin+Vector3.UP*end).y - origin.y

func _ready() -> void:
	var terrain := Terrain.new()
	terrain.build(self)
	await get_tree().physics_frame
	await get_tree().physics_frame
	space = get_world_3d().direct_space_state
	_check(terrain.shapes.filter(func(s): return s.kind == "tunnel").size() == 6, "Plan portal count")
	_near(_height(Vector2(3.25,1.14)),0.0,"ground")
	_near(GameConfig.rm_to_godot(3,0).y,-7.5*tan(deg_to_rad(1.5)),"crossfall")
	_near(GameConfig.rm_to_godot(3,7.5).y,0.0,"crown")
	for blue in [false,true]:
		# Top surfaces include 1 mm printed markings. Check both CAD halves.
		for sample in [[6.571,7.5,0.15],[6,12,0.2],[1.4,12.2,0.8],[2.75,12.2,0.6],[3.05,12.2,0.4],
				[9.7,7.4,0.2],[10.05,7.4,0.35],[10.14,7.4,0.3],[11.50,7.45,0.3],[5.5,1.0,0.2],[5.62,1.0,0.27],
				[12,2.085,0.2],[12,2.367,0.249],[12,2.80,0.30],
				[5,10.869-0.1/tan(deg_to_rad(23.0)),0.1],[9.314,2.466,0.1],
				[13.796,1.55,0.1],[2.415,7.5,0.20]]:
			var p := F.side(Vector2(sample[0],sample[1]),blue)
			_near(_height(p),sample[2],"surface at "+str(p))
		for t in F.PORTALS:
			var p := F.side(t.p,blue)
			var at_height: float = t.floor + 0.115
			var floor_z := _height(p,at_height)
			_near(floor_z,t.floor,t.id+" floor")
			_near(_height(p,at_height,0.90),t.soffit,t.id+" soffit")
			var axis := Vector3(t.across.x,0,-t.across.y)
			var origin := GameConfig.rm_to_godot(p.x,p.y,at_height)
			var left := _ray(origin,origin-axis*0.65)
			var right := _ray(origin,origin+axis*0.65)
			_near(left.distance_to(right),0.8,t.id+" width")
			_check(F.in_portal(p) and not F.in_portal(p+t.across*0.55),"portal footprint")
			var shape := BoxShape3D.new()
			shape.size = Vector3(0.44,0.225,0.46)
			var query := PhysicsShapeQueryParameters3D.new()
			query.shape = shape
			query.collision_mask = 1
			# The back of the highway hull is still over the 200 mm lip.
			var high_floor: float = 0.2 if t.id == "highway" else t.floor
			query.transform = Transform3D(Basis.IDENTITY,GameConfig.rm_to_godot(p.x,p.y,(high_floor+t.soffit)*0.5))
			_check(space.intersect_shape(query).is_empty(),t.id+" low hull clearance")
			shape.size.y = 0.34
			_check(not space.intersect_shape(query).is_empty(),t.id+" tall hull blocked")
		# No gap between the play surface and the steel sill on either axis.
		for probe in [Vector2(0.004,6.0),Vector2(3.3,0.004)]:
			_near(_height(F.side(probe,blue)),0.0,"surface at inside edge")
		var edge := F.side(Vector2(0,6.0),blue)
		_near(_height(edge + Vector2(0.01 if blue else -0.01,0)),2.4,"perimeter")
	await _traverse()
	print("Field checks: %d, failures: %d" % [count,failures])
	get_tree().quit(1 if failures else 0)


# Exercise the largest tunnel chassis on terrain without loading robot visuals.
func _traverse() -> void:
	const SPEED := 2.5
	var carts := []
	var longest := 0.0
	for route in [
		[Vector2(9.314,3.98),Vector2(9.314,1.38),0.0],
		[Vector2(9.314,1.38),Vector2(9.314,3.98),0.2],
		[Vector2(12.34,0.57),Vector2(15.8,0.57),0.2],
		[Vector2(17,1.54),Vector2(13.4,1.54),0.0],
		[Vector2(12,1.3),Vector2(12,4.2),0.2],
		[Vector2(6,9.8),Vector2(6,12.7),0.0],
		[Vector2(5,7.5),Vector2(8,7.5),0.0]]:
		var cart := CharacterBody3D.new()
		Robot.configure_chassis(cart, GameConfig.ARCHETYPES["tunnel_sentry"])
		# Opposing routes run simultaneously. Ignore only the other test carts.
		cart.collision_mask &= ~2
		cart.position=GameConfig.rm_to_godot(route[0].x,route[0].y,route[2]+0.03)
		add_child(cart)
		carts.append([cart,route])
		longest = maxf(longest, route[0].distance_to(route[1]))
	# Allow the longest route plus half a second for settling and slope changes.
	for i in ceili((longest / SPEED + 0.5) * Engine.physics_ticks_per_second):
		await get_tree().physics_frame
		for c in carts:
			var v: CharacterBody3D = c[0]
			var rm := GameConfig.godot_to_rm(v.position)
			var line: Vector2 = c[1][1]-c[1][0]
			var offset: Vector2 = c[1][1]-Vector2(rm.x,rm.y)
			if offset.dot(line)>0.0:
				v.velocity = Vector3(line.x,0,-line.y).normalized()*SPEED
				v.velocity.y = -0.17
				v.move_and_slide()
	for c in carts:
		var final := GameConfig.godot_to_rm(c[0].position)
		_check(Vector2(final.x,final.y).distance_to(c[1][1]) < 0.055, "Passage from %s to %s stuck at %s" % [c[1][0],c[1][1],final])
