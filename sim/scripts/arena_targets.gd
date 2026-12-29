extends RefCounted
## CAD visuals and gameplay hitboxes use the same local metre coordinates.
const Finishes = preload("res://scripts/arena_finishes.gd")
const BASE_MODEL := "res://assets/models/rmuc2027/base.glb"
const POST_MODEL := "res://assets/models/rmuc2027/outpost.glb"
const SHIELDS := {"Shield_R": 60.0, "Shield_L": -60.0, "Shield_Rear": 180.0}
const DEPLOY_TIME := 0.38
const POST_RADIUS := 0.2765
const POST_HEIGHT := 1.109

static func team_light(team: String, enabled := true) -> StandardMaterial3D:
	var mat := StandardMaterial3D.new()
	mat.cull_mode = BaseMaterial3D.CULL_DISABLED
	mat.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	mat.albedo_color = Color("ff241e") if team == "red" else Color("1680ff")
	if not enabled:
		mat.albedo_color = Color("222732")
	return mat

static func _cylinder(root: Node3D, radius: float, height: float, y: float) -> void:
	var body := StaticBody3D.new()
	var cs := CollisionShape3D.new()
	var shape := CylinderShape3D.new()
	shape.radius = radius
	shape.height = height
	cs.shape = shape
	cs.position.y = y
	body.add_child(cs)
	root.add_child(body)

static func _plate(parent: Node3D, team: String, kind: String, index: int,
		pose: Transform3D, render: bool) -> Area3D:
	var area := Area3D.new()
	area.name = "Armor_%d" % index
	area.transform = pose
	area.collision_layer = 4
	area.collision_mask = 0
	area.set_meta("team", team)
	area.set_meta("target_type", kind)
	area.set_meta("owner_id", team + "_" + kind)
	area.set_meta("plate_idx", index)
	area.set_meta("glyph", kind)
	area.set_meta("lightbar_span", 0.126)
	area.set_meta("plate_w", 0.141)
	area.set_meta("plate_h", 0.125)
	var cs := CollisionShape3D.new()
	var shape := BoxShape3D.new()
	shape.size = Vector3(0.141, 0.125, 0.018)
	cs.shape = shape
	area.add_child(cs)
	parent.add_child(area)
	if render:
		# Use the simulator's recognition glyph between the two actual CAD light guides.
		var label := MeshInstance3D.new()
		var face := QuadMesh.new()
		face.size = Vector2(0.099, 0.095)
		var ink := StandardMaterial3D.new()
		ink.albedo_texture = load("res://assets/textures/armor_%s.png" % kind)
		ink.roughness = 0.8
		ink.emission_enabled = true
		ink.emission_texture = ink.albedo_texture
		ink.emission = Color(0.15, 0.15, 0.15)
		face.material = ink
		label.mesh = face
		label.position.z = 0.003
		label.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		area.add_child(label)
	return area

static func build_base(parent: Node3D, team: String, render: bool) -> Dictionary:
	var root := Node3D.new()
	root.name = "Base_" + team
	var red := team == "red"
	root.position = GameConfig.get_node_godot_pos("R_BASE" if red else "B_BASE") + Vector3.UP * 0.2
	root.rotation.y = PI / 2 if red else -PI / 2
	parent.add_child(root)
	_cylinder(root, 0.48, 0.28, 0.14)
	_cylinder(root, 0.105, 0.63, 0.595)
	_cylinder(root, 0.16, 0.22, 1.015)
	var model: Node3D
	var led := team_light(team)
	if render:
		model = load(BASE_MODEL).instantiate()
		Finishes.apply(model)
		root.add_child(model)
		model.find_child("Body_LED").material_override = led
		var column := StandardMaterial3D.new()
		column.albedo_color = Color("cc0e12") if red else Color("0a3fcf")
		column.metallic = 0.18
		column.roughness = 0.38
		model.find_child("Column").material_override = column

	var petals: Array = []
	for key in SHIELDS:
		var yaw := Basis(Vector3.UP, deg_to_rad(SHIELDS[key]))
		var shield := AnimatableBody3D.new()
		shield.sync_to_physics = false
		shield.name = key
		root.add_child(shield)
		# The authored asset is fully deployed. Invert the measured 8.5° rotation
		# and radial displacement to reconstruct the matching closed shell.
		var deployed := Transform3D(yaw * Basis(Vector3.RIGHT, deg_to_rad(8.5)) * yaw.inverse(),
				yaw * Vector3(0, -0.032, 0.195))
		var closed := deployed.affine_inverse()
		shield.transform = closed
		if render:
			for suffix in ["", "_LED"]:
				var mesh: MeshInstance3D = model.find_child(key + suffix)
				mesh.reparent(shield, false)
				if suffix != "":
					mesh.material_override = led
		# Use three thin faces instead of a solid hull across the open firing lanes.
		for side in [-1, 0, 1]:
			var panel := ConvexPolygonShape3D.new()
			var pts := PackedVector3Array()
			for h in [0.0, 1.0]:
				var y := lerpf(0.282, 0.793, h)
				var r := lerpf(0.625, 0.56, h)
				var half := lerpf(0.142, 0.066, h)
				var left := Vector3(-half, y, r)
				var right := Vector3(half, y, r)
				if side != 0:
					left.x = side * half
					right = Vector3(side * lerpf(0.29, 0.126, h), y, 0.41)
				for point: Vector3 in [left, right]:
					pts.append(yaw * point)
					pts.append(yaw * (point + Vector3.BACK * 0.01))
			panel.points = pts
			var cs := CollisionShape3D.new()
			cs.shape = panel
			shield.add_child(cs)
		petals.append({"body": shield, "closed": closed})

	var plates: Array = []
	for i in 3:
		var yaw := Basis(Vector3.UP, i * TAU / 3.0)
		var pose := Transform3D(yaw * Basis(Vector3.RIGHT, deg_to_rad(-10.0)),
				yaw * Vector3(0, 0.3612155, 0.268))
		var plate := _plate(root, team, "base", i, pose, render)
		if render:
			for suffix in ["", "_LED"]:
				var mesh: MeshInstance3D = model.find_child("Lower_%d%s" % [i + 1, suffix])
				mesh.reparent(plate, false)
				mesh.transform = pose.affine_inverse()
				if suffix != "":
					mesh.name = "LedBars"
					mesh.material_override = led
		plates.append(plate)
	var info := {"root": root, "plates": plates, "petals": petals, "travel": 0.0,
			"stays": model.find_child("Stays") if render else null}
	update_base(info, team, DEPLOY_TIME)
	return info

static func update_base(info: Dictionary, team: String, dt: float) -> void:
	var state: Dictionary = MatchRules.team_state[team]
	var opened := bool(state.base_armor_open) or float(state.base_armor_temp_open_s) > 0.0
	var active := opened and float(state.base_hp) > 0.0
	if info.get("exposed") != active:
		info.exposed = active
		for plate in info.plates:
			plate.visible = active
			plate.collision_layer = 4 if active else 0
	var target := 1.0 if opened else 0.0
	if info.travel != target:
		info.travel = move_toward(info.travel, target, dt / DEPLOY_TIME)
		var amount := smoothstep(0.0, 1.0, info.travel)
		for petal in info.petals:
			petal.body.transform = petal.closed.interpolate_with(Transform3D.IDENTITY, amount)
	if is_instance_valid(info.stays):
		info.stays.visible = info.travel >= 0.98

static func build_outpost(parent: Node3D, team: String, render: bool) -> Dictionary:
	var root := Node3D.new()
	root.name = "Outpost_" + team
	var red := team == "red"
	# Mounted normal to the 1.5 degree platform, 453 mm above the local PVC.
	root.position = GameConfig.get_node_godot_pos("R_OUTPOST" if red else "B_OUTPOST")
	root.position.y += 0.453 - GameConfig.Field.DECK_HEIGHT
	root.basis = Basis(Vector3.UP, 0.0 if red else PI) * Basis(Vector3.RIGHT, deg_to_rad(1.5))
	parent.add_child(root)
	_cylinder(root, 0.225, 0.36, 0.18)
	_cylinder(root, 0.15, 1.10, 0.91)
	var rotor := Node3D.new()
	rotor.name = "PostRotor"
	rotor.position.y = POST_HEIGHT
	root.add_child(rotor)
	var strips := []
	if render:
		var model: Node3D = load(POST_MODEL).instantiate()
		Finishes.apply(model)
		root.add_child(model)
		for key in ["Rotor", "RotorLED"]:
			var moving: MeshInstance3D = model.find_child(key)
			moving.reparent(rotor, false)
			moving.position.y = -POST_HEIGHT
		strips = [model.find_child("MastLED"), rotor.get_node("RotorLED")]
	var plates := []
	for i in 3:
		var yaw := Basis(Vector3.UP, -PI / 2.0 - i * TAU / 3.0)
		var pos := yaw * Vector3(0, (i - 1) * 0.102, POST_RADIUS)
		var pose := Transform3D(yaw * Basis(Vector3.RIGHT, deg_to_rad(15.0)), pos)
		plates.append(_plate(rotor, team, "outpost", i, pose, render))
	return {"root": root, "rotor": rotor, "plates": plates, "strips": strips}
