extends RefCounted
## The CAD arms, LEDs and the ten target planes rotate in one common frame.
const Finishes = preload("res://scripts/arena_finishes.gd")
const RUNE_MODEL := "res://assets/models/rmuc2027/rune.glb"
const PIVOT_Y := 2.60
const ARM_RADIUS := 0.70
const PLATE_Z := 0.320
const Rune = preload("res://scripts/rune_mechanism.gd")
const ARM_SHADER = preload("res://scripts/rune_arm.gdshader")
const PLATE_SHADER = preload("res://scripts/rune_plate.gdshader")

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
		var tint := Color("fb0205") if team == "red" else Color("005aff")
		if model:
			var hub := StandardMaterial3D.new()
			hub.cull_mode = BaseMaterial3D.CULL_DISABLED
			hub.albedo_color = Color("24262b")
			hub.emission_enabled = true
			hub.emission = tint
			hub.emission_energy_multiplier = 0.0
			rotor.set_meta(team + "_mat", hub)
			var logo: MeshInstance3D = model.find_child(team + "_hub")
			logo.material_override = hub
			# Lift the stationary logo off the coincident rotating CAD hub surface.
			logo.position.z += face * 0.006
		var face_basis := Basis(Vector3.UP, 0.0 if face > 0.0 else PI)
		for i in 5:
			var basis := face_basis * Basis(Vector3.BACK, i * TAU / 5.0)
			var pose := Transform3D(basis, Vector3(0, 0, face * PLATE_Z))
			var blade := _create_blade_target(rotor, team, i, pose)
			blades.append(blade)
			if model:
				var led: MeshInstance3D = model.find_child("%s_led_%d" % [team, i])
				led.reparent(rotor, false)
				var arm := ShaderMaterial.new()
				arm.shader = ARM_SHADER
				arm.set_shader_parameter("radial", Vector2(basis.y.x, basis.y.y))
				arm.set_shader_parameter("tint", tint)
				led.material_override = arm
				blade.arm = arm
				blade.plate = _add_plate(blade.root, tint)
				led.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		rotor.set_meta(team + "_blades", blades)
	return rotor

func _create_blade_target(rotor: Node3D, team_key: String, idx: int, b_pose: Transform3D) -> Dictionary:
	var target_root := Node3D.new()
	target_root.name = "RuneBlade_%s_%d" % [team_key, idx]
	target_root.transform = b_pose * Transform3D(Basis.IDENTITY, Vector3(0.0, ARM_RADIUS, 0.0))
	rotor.add_child(target_root)

	# Both the shader and the circular sensor use the plate's own XY coordinates.
	var area := Area3D.new()
	area.name = "RuneHitbox_%s_%d" % [team_key, idx]
	area.collision_layer = 4
	area.collision_mask = 0
	area.set_meta("team", team_key)
	area.set_meta("owner_id", team_key + "_rune")
	area.set_meta("target_type", "rune_blade")
	area.set_meta("plate_idx", idx)
	var diameter := 2.0 * Rune.PLATE_RADIUS
	area.set_meta("plate_w", diameter)
	area.set_meta("plate_h", diameter)
	var cs := CollisionShape3D.new()
	var sensor := CylinderShape3D.new()
	sensor.radius = Rune.PLATE_RADIUS
	sensor.height = 0.004
	cs.rotation.x = PI / 2.0
	cs.shape = sensor
	area.add_child(cs)
	target_root.add_child(area)

	return {"root": target_root, "area": area, "idx": idx}

func _add_plate(root: Node3D, tint: Color) -> ShaderMaterial:
	var plate := MeshInstance3D.new()
	var face := QuadMesh.new()
	face.size = Vector2(0.308, 0.308)
	var display := ShaderMaterial.new()
	display.shader = PLATE_SHADER
	display.set_shader_parameter("tint", tint)
	plate.mesh = face
	plate.material_override = display
	plate.position.z = 0.002
	plate.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	root.add_child(plate)
	return display

static func update_lights(rotor: Node3D, teams: Dictionary, now: float) -> void:
	for team in teams:
		var s: Dictionary = teams[team]
		var hub: StandardMaterial3D = rotor.get_meta(team + "_mat")
		var complete: bool = s.buff_type != ""
		var active: bool = s.operator_until > 0.0
		hub.emission_energy_multiplier = 1.35 if complete or active else 0.0
		for b in rotor.get_meta(team + "_blades"):
			var target: bool = b.idx in s.targets
			var hit: bool = b.idx in s.lit_blades and s.next_group == 0.0
			var progress := 1.0 if hit or complete else 0.0
			if active and s.window_type == "large" and s.next_group == 0.0:
				progress = float(s.lit_count) / 5.0
			var mode := 3 if complete else (1 if target else (2 if hit else 0))
			if b.get("mode", -1) != mode or b.get("progress", -1.0) != progress:
				b.mode = mode
				b.progress = progress
				b.plate.set_shader_parameter("mode", mode)
				b.arm.set_shader_parameter("target", target)
				b.arm.set_shader_parameter("complete", complete)
				b.arm.set_shader_parameter("progress", progress)
			if target:
				b.arm.set_shader_parameter("phase", fposmod(now * 5.0, 1.0))
