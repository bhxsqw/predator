extends RefCounted
## The CAD arms, LEDs and the ten target planes rotate in one common frame.
const Finishes = preload("res://scripts/arena_finishes.gd")
const RUNE_MODEL := "res://assets/models/rmuc2027/rune.glb"
const PIVOT_Y := 2.60
const ARM_RADIUS := 0.70

func build(parent: Node3D) -> Node3D:
	var frame := Node3D.new()
	frame.name = "EnergyMechanism"
	frame.position = Vector3(14.0, PIVOT_Y, 7.5)
	frame.rotation.y = PI / 4.0
	parent.add_child(frame)
	var rotor := Node3D.new()
	rotor.name = "EnergyMechanismRotor"
	frame.add_child(rotor)
	var model: Node3D
	if DisplayServer.get_name() != "headless":
		model = load(RUNE_MODEL).instantiate()
		Finishes.apply(model)
		frame.add_child(model)
		model.find_child("Rotor").reparent(rotor, false)
	for face: float in [-1.0, 1.0]:
		var team := "blue" if face > 0.0 else "red"
		var blades := []
		var hub := StandardMaterial3D.new()
		hub.cull_mode = BaseMaterial3D.CULL_DISABLED
		hub.albedo_color = Color("ff1822") if team == "red" else Color("1278ff")
		hub.emission_enabled = true
		hub.emission = hub.albedo_color
		rotor.set_meta(team + "_mat", hub)
		if model:
			model.find_child(team + "_hub").material_override = hub
		var face_basis := Basis(Vector3.UP, 0.0 if face > 0.0 else PI)
		for i in 5:
			var basis := face_basis * Basis(Vector3.BACK, i * TAU / 5.0)
			var pose := Transform3D(basis, Vector3(0, 0, face * 0.33))
			var blade := _create_blade_target(rotor, team, i, pose)
			blades.append(blade)
			if model:
				var led: MeshInstance3D = model.find_child("%s_led_%d" % [team, i])
				led.reparent(rotor, false)
				led.material_override = blade.mat
				led.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		rotor.set_meta(team + "_blades", blades)
	return rotor

func _create_blade_target(rotor: Node3D, team_key: String, idx: int, b_pose: Transform3D) -> Dictionary:
	var target_root := Node3D.new()
	target_root.name = "RuneBlade_%s_%d" % [team_key, idx]
	target_root.transform = b_pose * Transform3D(Basis.IDENTITY, Vector3(0.0, ARM_RADIUS, 0.0))
	rotor.add_child(target_root)

	# Authoritative Layer 4 Area3D hitbox for 17mm projectiles (real RMUC 350mm bullseye target!)
	var area := Area3D.new()
	area.name = "RuneHitbox_%s_%d" % [team_key, idx]
	area.collision_layer = 4
	area.collision_mask = 0
	area.set_meta("team", team_key)
	area.set_meta("owner_id", team_key + "_rune")
	area.set_meta("target_type", "rune_blade")
	area.set_meta("plate_idx", idx)
	area.set_meta("plate_w", 0.38)
	area.set_meta("plate_h", 0.38)
	var cs := CollisionShape3D.new()
	var bs := BoxShape3D.new()
	bs.size = Vector3(0.38, 0.38, 0.075)
	cs.shape = bs
	area.add_child(cs)
	target_root.add_child(area)

	var mat := StandardMaterial3D.new()
	var base_c := Color("ff1822") if team_key == "red" else Color("1278ff")
	mat.albedo_color = Color(0.10, 0.11, 0.14)
	mat.emission_enabled = true
	mat.emission = base_c
	mat.emission_energy_multiplier = 0.0
	mat.roughness = 0.32

	mat.cull_mode = BaseMaterial3D.CULL_DISABLED
	return {"root": target_root, "area": area, "mat": mat, "idx": idx}
